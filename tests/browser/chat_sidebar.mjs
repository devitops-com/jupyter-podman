#!/usr/bin/env node
// The chat beside the notebook, in a browser: the researcher types, the agent works, and what is in front stays there,
// with the keyboard. Started by chat_sidebar.sh, which makes the container. agent() calls an MCP tool of the server, as
// an agent does.
import { chromium } from 'playwright';
import { execFile } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const { URL, TOKEN, CONTAINER, WORK_DIR } = process.env;
const MIN_WIDTH = 560; // config/custom/custom.css
const ART = path.resolve(import.meta.dirname, 'artifacts', `chat_sidebar-${new Date().toISOString().replace(/[:.]/g, '-').slice(0, 19)}`);
fs.mkdirSync(ART, { recursive: true });

const assert = (ok, message) => { if (!ok) throw new Error(message); };
const sleep = ms => new Promise(done => setTimeout(done, ms));
const written = file => (fs.existsSync(path.join(WORK_DIR, file)) ? fs.readFileSync(path.join(WORK_DIR, file), 'utf8') : '');
let failed = 0;
async function check(name, test) {
    if (process.env.ONLY && !name.match(process.env.ONLY)) return;
    try {
        console.log(`ok    ${name}${await test().then(info => (info ? ` (${info})` : ''))}`);
    } catch (e) {
        failed++;
        console.log(`FAIL  ${name}\n        ${e.message.split('\n')[0]}`);
    }
    await page.screenshot({ path: path.join(ART, `${name.replace(/\W+/g, '-')}.png`) });
}

function notebook(name, ...sources) {
    const cells = sources.map((source, i) => ({ cell_type: 'code', metadata: {}, id: `code${i + 1}`, source, outputs: [], execution_count: null }));
    const kernelspec = { name: 'python3', display_name: 'Python 3 (ipykernel)', language: 'python' };
    fs.writeFileSync(path.join(WORK_DIR, `${name}.ipynb`), JSON.stringify({ cells, metadata: { kernelspec }, nbformat: 4, nbformat_minor: 5 }));
}
const writes = (file, text) => `with open("/work/${file}", "a") as f: f.write("${text}")`;

const CALL = `
import asyncio, json, sys
from fastmcp import Client
async def main():
    async with Client("http://localhost:3001/mcp") as client:
        result = await client.call_tool(sys.argv[1], json.loads(sys.argv[2]))
        print(result.content[0].text if result.content else "")
asyncio.run(main())`;
const agent = (tool, args) => new Promise((done, fail) => {
    const child = execFile('podman', ['exec', '-i', CONTAINER, '/opt/venv/bin/python', '-', tool, JSON.stringify(args)], (error, out, err) => {
        if (error) return fail(new Error(`${tool}: ${err.trim().split('\n').pop()}`));
        // create_notebook answers with a sentence, add_cell with nothing, the others with JSON.
        return /error|"success": ?false/i.test(out) && !/status_by_cell_id/.test(out) ? fail(new Error(`${tool}: ${out.trim()}`)) : done(out);
    });
    child.stdin.end(CALL);
});

// What the researcher sees. By the tabs, not by what is visible: the browser counts a tab in the background as visible.
const screen = () => page.evaluate(() => {
    const tabs = [...document.querySelectorAll('#jp-main-dock-panel .lm-TabBar-tab')];
    const front = tabs.find(tab => tab.classList.contains('lm-mod-current'));
    const panel = document.getElementById(front?.dataset.id);
    const terminal = document.querySelector('.jp-Terminal')?.getBoundingClientRect();
    const focused = document.activeElement;
    const name = tab => tab?.textContent.trim().replace('.ipynb', '');
    return {
        front: name(front), tabs: tabs.map(name), id: panel?.id,
        cells: panel?.querySelectorAll('.jp-Cell').length,
        kernel: panel?.querySelector('.jp-Notebook-ExecutionIndicator')?.dataset.status,
        chat: terminal?.width ? Math.round(terminal.width) : 0,
        beside: Boolean(terminal?.width && panel && panel.getBoundingClientRect().right <= terminal.left + 1),
        keyboard: focused.closest('.jp-Terminal') ? 'chat' : focused.closest('.cm-editor') ? 'cell' : focused.closest('.jp-Notebook') ? 'notebook' : focused.tagName,
    };
});
async function until(what, test, timeout = 20000) {
    const end = Date.now() + timeout;
    let now;
    while (Date.now() < end) { now = await screen(); if (test(now)) return now; await sleep(100); }
    throw new Error(`not seen: ${what}; the screen: ${JSON.stringify(now)}`);
}

// The researcher types without a pause, from before the agent acts until well after. Letters that are shortcuts of a
// notebook: a and b add a cell, x cuts one, d d deletes one.
async function typeWhile(act) {
    const before = await screen();
    let acting = true;
    const acted = act().finally(() => { acting = false; });
    acted.catch(() => undefined);
    let text = '';
    for (let after = 0; after < 40; after += acting ? 0 : 1) {
        await page.keyboard.type('add a bar and dd xx '[text.length % 20]);
        text += 'add a bar and dd xx '[text.length % 20];
        await sleep(40);
    }
    await acted;
    const now = await screen();
    for (const what of ['front', 'cells', 'keyboard']) assert(now[what] === before[what], `${what}: ${before[what]}, then ${now[what]}`);
    return text.trimEnd();
}
async function typeInChatWhile(act) {
    fs.rmSync(path.join(WORK_DIR, 'typed.txt'), { force: true });
    await page.locator('.jp-Terminal').first().click();
    await page.keyboard.type('cat > /work/typed.txt\n');
    await sleep(500);
    const text = await typeWhile(act);
    await page.keyboard.type('\n');
    await page.keyboard.press('Control+d');
    await sleep(500);
    const arrived = written('typed.txt').trimEnd();
    assert(arrived === text, `of ${text.length} characters typed, ${arrived.length} reached the chat`);
    return `${text.length} characters typed`;
}
async function typeInCellWhile(act) {
    const editor = page.locator(`[id="${(await screen()).id}"] .jp-CodeCell .cm-content`).first();
    await editor.click();
    await page.keyboard.press('Control+End');
    await page.keyboard.type('\n# ');
    const text = await typeWhile(act);
    const arrived = (await editor.innerText()).split('\n').pop().slice(2).trimEnd();
    assert(arrived === text, `of ${text.length} characters typed, ${arrived.length} reached the cell`);
    return `${text.length} characters typed`;
}
// All that an agent does with a notebook, a new one and one that is there.
async function work(made, there) {
    await agent('create_notebook', { file_path: `${made}.ipynb` });
    await agent('add_cell', { file_path: `${made}.ipynb`, content: writes('made.txt', made) });
    await agent('run_all_cells', { file_path: `/work/${made}.ipynb` }); // as create_notebook names it
    await agent('open_file', { file_path: `${there}.ipynb` });
    await agent('run_cell', { file_path: `/work/${there}.ipynb`, cell_id: 'code1' });
    await agent('open_file', { file_path: `nokernel-${there}.ipynb` });
    const { tabs } = await screen();
    assert(tabs.includes(made) && tabs.includes(there), `no tab of the agent's notebooks: ${tabs}`);
}

async function launch() {
    const ways = [{}, { channel: 'chrome' }, { executablePath: '/usr/bin/chromium' }, ...(process.env.CHROME ? [{ executablePath: process.env.CHROME }] : [])];
    const errors = [];
    for (const way of ways) {
        try { return await chromium.launch(way); } catch (e) { errors.push(e.message.split('\n')[0]); }
    }
    throw new Error(`no browser: ${errors.join('; ')}`);
}

fs.mkdirSync(path.join(WORK_DIR, 'project'));
notebook('mine', writes('mine.txt', 'x'));
notebook('there', writes('there.txt', 'x'));
notebook('there2', writes('there.txt', 'x'));
notebook('order', ...[1, 2, 3, 4, 5].map(i => writes('order.txt', i)));
notebook('fails', writes('fails.txt', 1), 'raise ValueError("no")', ...Array(100).fill(writes('fails.txt', 3)));
notebook('slow', 'import time; time.sleep(12)', writes('slow.txt', 'x'));
for (const name of ['there', 'there2']) { // without the name of a kernel
    const file = path.join(WORK_DIR, `nokernel-${name}.ipynb`);
    fs.writeFileSync(file, JSON.stringify({ ...JSON.parse(written(`${name}.ipynb`)), metadata: {} }));
}
const browser = await launch();
const context = await browser.newContext({ viewport: { width: 1600, height: 900 } });
await context.request.get(`${URL}/lab`, { headers: { Authorization: `token ${TOKEN}` } });
const page = await context.newPage();
const errors = [];
const asked = []; // JupyterLab's requests for news and updates
page.on('pageerror', e => errors.push(String(e)));
page.on('request', r => { if (/\/lab\/api\/(news|update)/.test(r.url())) asked.push(r.url()); });
await page.goto(`${URL}/lab`);
await until('the launcher', now => now.front === 'Launcher', 60000);

await check('the only notebook, made by the agent: it stays behind the launcher', async () => {
    await agent('create_notebook', { file_path: 'only.ipynb' });
    const now = await until('its tab', s => s.tabs.includes('only'));
    await sleep(2000);
    assert((await screen()).front === 'Launcher' && now.tabs.length === 2, `in front: ${(await screen()).front}, of ${now.tabs}`);
});
await check('a click on its tab brings it to the front', async () => {
    await page.locator('#jp-main-dock-panel .lm-TabBar-tab', { hasText: 'only.ipynb' }).click();
    await until('it, in front', now => now.front === 'only');
});
await check('the menu exports a notebook to HTML, and asks nothing', async () => {
    await page.click('#jp-MainMenu >> text=File');
    await page.hover('.lm-Menu >> text=Save and Export Notebook As');
    const answer = context.waitForEvent('response', { predicate: r => r.url().includes('/nbconvert/html/'), timeout: 15000 }).catch(() => null);
    await page.locator('.lm-Menu-itemLabel', { hasText: /^HTML$/ }).click();
    const file = await answer;
    assert(await page.locator('.jp-Dialog').count() === 0, 'a question is on the screen');
    assert(file?.ok() && /attachment.*\.html/.test(file.headers()['content-disposition']), `no file came: ${file?.status()}`);
});
const card = (section, title) => page.locator('.jp-Launcher-section', { has: page.locator('.jp-Launcher-sectionTitle', { hasText: section }) })
    .locator('.jp-LauncherCard', { has: page.getByText(title, { exact: true }) });
await check('a new chat opens beside the notebook, and not as a tab', async () => {
    await page.locator('#jp-main-dock-panel .lm-TabBar-tab', { hasText: 'Launcher' }).click();
    const { tabs } = await screen();
    await page.locator('.jp-DirListing-item', { hasText: 'project' }).dblclick();
    await page.locator('.jp-BreadCrumbs', { hasText: 'project' }).waitFor();
    await card('Other', 'Chat').click();
    const chat = page.locator('#jp-right-stack [id="JupyterlabChat:sidepanel"]');
    await chat.locator('.jp-chat-input-container, [contenteditable], textarea').first().waitFor();
    const { width } = await chat.boundingBox();
    assert(width >= MIN_WIDTH, `the chat is ${width} px wide`);
    assert(String((await screen()).tabs) === String(tabs), `tabs: ${(await screen()).tabs}`);
    assert(fs.existsSync(path.join(WORK_DIR, 'project/untitled.chat')), 'it is not in the folder that the file browser shows');
    await page.locator('.jp-BreadCrumbs-home').click();
    await page.locator('.jp-DirListing-item', { hasText: 'mine.ipynb' }).waitFor();
});
await check('nor does one from the command palette', async () => {
    const { tabs } = await screen();
    const chats = () => fs.readdirSync(WORK_DIR).filter(file => file.endsWith('.chat')).length;
    const before = chats();
    await page.keyboard.press('Control+Shift+C');
    await page.locator('#command-palette input').first().fill('Create a new chat');
    await page.locator('#command-palette .lm-CommandPalette-item', { hasText: 'Create a new chat' }).first().click();
    for (let i = 0; i < 100 && chats() === before; i++) await sleep(100);
    assert(chats() === before + 1, `${chats() - before} new chats`);
    await sleep(2000);
    assert(String((await screen()).tabs) === String(tabs), `tabs: ${(await screen()).tabs}`);
});
await check('a terminal opens beside the notebook, wide enough', async () => {
    await page.locator('#jp-main-dock-panel .lm-TabBar-tab', { hasText: 'Launcher' }).click();
    await page.locator('.jp-LauncherCard', { hasText: 'Terminal' }).first().click();
    await until('a terminal', now => now.chat);
    await page.locator('.jp-DirListing-item', { hasText: 'mine.ipynb' }).dblclick();
    const now = await until('the notebook, and the terminal beside it', s => s.front === 'mine' && s.kernel === 'idle' && s.beside);
    assert(now.chat >= MIN_WIDTH, `the terminal is ${now.chat} px wide`);
});
await check('JupyterLab does not ask about news over the chat', async () => {
    const says = await page.locator('.Toastify__toast').allInnerTexts();
    assert(says.length === 0, `it says: ${says.join('; ')}`);
    assert(asked.length === 0, `it looks for news or updates: ${asked}`);
});
await check('the agent makes, opens and runs notebooks while the researcher writes to it: no key is lost', () => typeInChatWhile(() => work('made', 'there')));
await check('the same while the researcher types in a cell', () => typeInCellWhile(() => work('made2', 'there2')));
await check('the same while the agent runs the notebook that the researcher types in', async () => {
    const typed = await typeInCellWhile(async () => {
        await agent('run_all_cells', { file_path: 'mine.ipynb' });
        await agent('run_cell', { file_path: 'mine.ipynb', cell_id: 'code1' });
    });
    assert(written('mine.txt') === 'xx', `the cell ran ${written('mine.txt').length} times, not 2`);
    return typed;
});
await check('what the agent ran, ran once', async () => {
    assert(written('made.txt') === 'mademade2', `made: ${written('made.txt')}`);
    assert(written('there.txt') === 'xx', `there: ${written('there.txt')}`);
});
await check('"run all cells" opens a notebook that is not open, and runs its cells in order', async () => {
    const answer = await agent('run_all_cells', { file_path: 'order.ipynb' });
    assert(written('order.txt') === '12345', `ran: ${written('order.txt')}`);
    assert((answer.match(/"ok"/g) ?? []).length === 5, `the agent is told: ${answer.trim()}`);
    assert((await screen()).front === 'mine', `in front: ${(await screen()).front}`);
});
await check('"run all cells" stops at a cell that fails, and says so', async () => {
    const answer = await agent('run_all_cells', { file_path: 'fails.ipynb' });
    await sleep(1000);
    assert(written('fails.txt') === '1', `ran: ${written('fails.txt')}`);
    assert(/{"code1": ?"ok", ?"code2": ?"error"}/.test(answer.replace(/\s+/g, ' ')), `the agent is told: ${answer.trim()}`);
});
await check('"run all cells" goes on after the agent has its answer', async () => {
    const answer = await agent('run_all_cells', { file_path: 'slow.ipynb' });
    assert(/timed_out/.test(answer) && written('slow.txt') === '', `the agent is told: ${answer.trim()}`);
    for (let i = 0; i < 100 && !written('slow.txt'); i++) await sleep(100);
    assert(written('slow.txt') === 'x', 'the second cell did not run');
});
await check('the layout is there again after a reload', async () => {
    await sleep(2000); // JupyterLab saves it a second after the last change
    await page.reload();
    const now = await until('a notebook, and the terminal beside it', s => s.beside, 60000);
    assert(now.chat >= MIN_WIDTH, `the terminal is ${now.chat} px wide`);
});
const terminals = async () => (await (await context.request.get(`${URL}/api/terminals`)).json()).map(terminal => terminal.name).sort();
await check('the launcher has an icon for each agent that is here, with its logo', async () => {
    await page.locator('#filebrowser [data-jp-item-name="new-launcher"]').first().click(); // it does not come back by itself
    await until('the launcher', now => now.front === 'Launcher');
    for (const title of ['Claude Code', 'OpenCode', 'Pi']) {
        const logo = card('Console', title).locator('img');
        assert(await logo.evaluate(img => img.src.startsWith('data:image/svg') && img.complete && img.naturalWidth > 0), `${title}: no logo`);
    }
    assert(await card('Console', 'Codex').count() === 0, 'Codex is not installed, and has an icon');
});
await check('a click on it starts the agent beside the notebook, and the terminal closes when the agent ends', async () => {
    const [before, tabs, running] = [await page.locator('.jp-Terminal').count(), (await screen()).tabs, await terminals()];
    await card('Console', 'Claude Code').click();
    await page.locator('#jp-right-stack .jp-Terminal').nth(before).waitFor();
    await sleep(1000);
    await page.keyboard.type('hello\n');
    for (let i = 0; i < 50 && !written('told.txt'); i++) await sleep(100);
    assert(written('told.txt') === 'hello\n', `the agent was told: ${written('told.txt')}`);
    assert(String(await terminals()) === String([...running, 'claude1'].sort()), `terminals: ${await terminals()}`);
    await page.keyboard.type('exit\n');
    for (let i = 0; i < 50 && await page.locator('.jp-Terminal').count() !== before; i++) await sleep(100);
    assert(await page.locator('.jp-Terminal').count() === before, 'its terminal is still on the screen');
    assert(String(await terminals()) === String(running), `terminals: ${await terminals()}`);
    assert(String((await screen()).tabs) === String(tabs), `tabs: ${(await screen()).tabs}`);
});
// The web agents, each asked for a notebook, as a researcher does: a click in the panel, and typing.
const WEB_AGENT = '#jp-right-stack .jp-MainAreaWidget.jp-ServerProxy:not(.lm-mod-hidden) iframe'; // the one that is shown
async function askWebAgent(title) {
    const name = `web-${title.toLowerCase().replace(' ', '-')}.ipynb`;
    await until('the launcher', now => now.front === 'Launcher');
    const { tabs } = await screen();
    await card('Console', title).click();
    const panel = page.locator(WEB_AGENT);
    await panel.waitFor({ timeout: 60000 });
    const input = panel.contentFrame().locator('textarea, [contenteditable=true]').first();
    await input.waitFor({ state: 'attached', timeout: 60000 });
    await sleep(3000);
    const box = await panel.boundingBox();
    assert(box.width >= MIN_WIDTH, `the panel is ${box.width} px wide`);
    // OpenCode draws its page itself: what is typed goes to an input field that cannot be seen, after a click into the picture.
    if (title === 'OpenCode Web') await page.mouse.click(box.x + box.width / 2, box.y + box.height - 95); else await input.focus();
    await page.keyboard.type(`Make a notebook named ${name}`);
    await sleep(300);
    await page.keyboard.press('Enter');
    for (let i = 0; i < 300 && !written(name); i++) await sleep(100);
    assert(written(name), 'it made no notebook');
    const now = await screen();
    assert(now.front === 'Launcher' && now.tabs.filter(tab => !tab.startsWith('web-')).length === tabs.filter(tab => !tab.startsWith('web-')).length, `in front: ${now.front}, of ${now.tabs}`);
}
// Images that reached the model: model_stub.py writes down what it is sent.
const pictures = () => new Promise(done => execFile('podman', ['exec', CONTAINER, 'grep', '-c', 'image_url', '/tmp/stub.log'], (_, out) => done(Number(out))));
async function showWebAgent(title) {
    const before = await pictures();
    const frame = page.locator(WEB_AGENT).contentFrame();
    await frame.locator('input[type=file]').first().setInputFiles({ name: 'dot.png', mimeType: 'image/png', buffer: await page.screenshot({ clip: { x: 0, y: 0, width: 64, height: 64 } }) });
    await sleep(1000);
    await frame.locator('textarea, [contenteditable=true]').first().focus();
    await page.keyboard.type('What is in this picture?');
    await sleep(300);
    await page.keyboard.press('Enter');
    for (let i = 0; i < 100 && await pictures() === before; i++) await sleep(200);
    assert(await pictures() > before, 'the model got no image');
}
for (const title of ['OpenCode Web', 'OpenWork', 'OpenWorker']) {
    await check(`${title} opens beside the notebook, and makes one when asked`, () => askWebAgent(title));
    // OpenCode draws its page itself: there is no field for a file to be found.
    if (title !== 'OpenCode Web') await check(`${title} shows the model a picture`, () => showWebAgent(title));
}
await check("OpenWorker knows the model's context", async () => {
    const log = await new Promise(done => execFile('podman', ['logs', CONTAINER], { maxBuffer: 1e8 }, (_, out, err) => done(out + err)));
    assert(!/has no context window/.test(log), log.match(/.*has no context window.*/)?.[0]);
});
await check('the web agents are there again after a reload', async () => {
    await sleep(2000);
    await page.reload();
    await page.locator('#jp-right-stack .jp-ServerProxy iframe').first().waitFor({ state: 'attached', timeout: 60000 });
    assert(await page.locator('#jp-right-stack .jp-ServerProxy iframe').count() === 3, 'not all three');
});
await check('no error in the page', async () => assert(errors.length === 0, `${errors.length}: ${errors[0]}`));
await browser.close();
console.log(failed ? `${failed} failed; screenshots: ${ART}` : 'all passed');
process.exit(failed ? 1 : 0);
