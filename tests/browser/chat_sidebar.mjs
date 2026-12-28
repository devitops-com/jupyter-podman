#!/usr/bin/env node
// The chat beside the notebook, in the real JupyterLab UI. Started by chat_sidebar.sh, which makes the container.
//
// The researcher is the browser; the agent is agent(): a call of an MCP tool of the server, as the agent makes it.
// What the researcher types goes to `cat` in the terminal and comes back as a file, so a lost key is seen.
import { chromium } from 'playwright';
import { execFile } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const { URL, TOKEN, CONTAINER, WORK_DIR } = process.env;
const ART = path.resolve(import.meta.dirname, 'artifacts', `chat-${new Date().toISOString().replace(/[:.]/g, '-').slice(0, 19)}`);
const MIN_WIDTH = 560; // config/custom/custom.css
fs.mkdirSync(ART, { recursive: true });

const assert = (ok, message) => { if (!ok) throw new Error(message); };
const sleep = ms => new Promise(done => setTimeout(done, ms));
let failed = 0;
async function check(page, name, test) {
    try {
        console.log(`ok    ${name}${await test().then(info => (info ? ` (${info})` : ''))}`);
    } catch (e) {
        failed++;
        console.log(`FAIL  ${name}\n        ${e.message.split('\n')[0]}`);
    }
    await page.screenshot({ path: path.join(ART, `${name.replace(/\W+/g, '-')}.png`) });
}

function notebook(name, source, metadata = { kernelspec: { name: 'python3', display_name: 'Python 3 (ipykernel)', language: 'python' } }) {
    const cells = [
        { cell_type: 'markdown', metadata: {}, id: 'title', source: `# ${name}` },
        { cell_type: 'code', metadata: {}, id: 'code', source, outputs: [], execution_count: null },
    ];
    fs.writeFileSync(path.join(WORK_DIR, `${name}.ipynb`), JSON.stringify({ cells, metadata, nbformat: 4, nbformat_minor: 5 }));
}

const CALL = `
import asyncio, json, sys
from fastmcp import Client
async def main():
    async with Client("http://localhost:3001/mcp") as client:
        result = await client.call_tool(sys.argv[1], json.loads(sys.argv[2]))
        print(result.content[0].text)
asyncio.run(main())`;
const agent = (tool, args) => new Promise((done, fail) => {
    const child = execFile('podman', ['exec', '-i', CONTAINER, '/opt/venv/bin/python', '-', tool, JSON.stringify(args)], (error, out, err) => {
        if (error) return fail(new Error(`${tool}: ${err.trim().split('\n').pop()}`));
        return JSON.parse(out).success ? done() : fail(new Error(`${tool}: ${out.trim()}`));
    });
    child.stdin.end(CALL);
});

// What the researcher sees: the notebooks in front (more than one in a split), the terminal, and where the keyboard is.
// By the tabs, not by what is visible: the browser counts a notebook in a background tab as visible.
const screen = page => page.evaluate(() => {
    const front = [...document.querySelectorAll('#jp-main-dock-panel .lm-TabBar-tab.lm-mod-current')]
        .map(tab => ({ name: tab.textContent.trim().replace('.ipynb', ''), panel: document.getElementById(tab.dataset.id) }));
    const notebook = front[0]?.panel?.getBoundingClientRect();
    const box = document.querySelector('.jp-Terminal')?.getBoundingClientRect();
    const terminal = box?.width ? { left: Math.round(box.left), width: Math.round(box.width) } : null;
    const focused = selector => document.activeElement.closest(selector) !== null;
    return {
        front: front.map(tab => tab.name),
        id: front[0]?.panel?.id,
        cells: front[0]?.panel?.querySelectorAll('.jp-Cell').length,
        width: Math.round(notebook?.width ?? 0),
        kernel: front[0]?.panel?.querySelector('.jp-Notebook-ExecutionIndicator')?.dataset.status ?? '',
        terminal,
        beside: Boolean(notebook?.width && terminal && notebook.right <= terminal.left + 1),
        focus: focused('.jp-Terminal') ? 'chat' : focused('.jp-Dialog') ? 'dialog' : focused('.jp-Notebook') ? 'notebook' : document.activeElement.tagName,
    };
});
async function until(page, what, test, timeout = 8000) {
    const end = Date.now() + timeout;
    let now;
    while (Date.now() < end) { now = await screen(page); if (test(now)) return now; await sleep(100); }
    throw new Error(`not seen: ${what}; the screen: ${JSON.stringify(now)}`);
}
const inFront = name => s => s.front.length === 1 && s.front[0] === name && s.cells > 0;

// The researcher types without a pause, from before the agent acts until well after.
async function typeWhile(page, act, between = async () => undefined) {
    const file = path.join(WORK_DIR, 'typed.txt');
    fs.rmSync(file, { force: true });
    await page.keyboard.type('cat > /work/typed.txt\n');
    await page.waitForTimeout(500);
    let acting = true;
    let end = Infinity;
    const acted = act().finally(() => { acting = false; end = Date.now() + 2500; });
    acted.catch(() => undefined);
    let text = '';
    while (acting || Date.now() < end) {
        const next = 'add a bar and dd xx '[text.length % 20]; // a, b, d d and x are notebook shortcuts
        await page.keyboard.type(next);
        text += next;
        await between(text.length);
        await sleep(40);
    }
    // Back to the shell in any case: the next check needs it.
    if ((await screen(page)).focus !== 'chat') await page.locator('.jp-Terminal').first().click();
    await page.keyboard.type('\n');
    await page.keyboard.press('Control+d');
    await page.waitForTimeout(500);
    await acted;
    const arrived = fs.existsSync(file) ? fs.readFileSync(file, 'utf8').trimEnd() : '';
    assert(arrived === text.trimEnd(), `of ${text.trimEnd().length} characters typed, ${arrived.length} reached the chat`);
    return `${text.length} characters typed`;
}

async function launch() {
    const ways = [{}, { channel: 'chrome' }, { executablePath: '/usr/bin/chromium' }, ...(process.env.CHROME ? [{ executablePath: process.env.CHROME }] : [])];
    const errors = [];
    for (const way of ways) {
        try { return await chromium.launch(way); } catch (e) { errors.push(e.message.split('\n')[0]); }
    }
    throw new Error(`no browser: ${errors.join('; ')}`);
}

// How often the cell of tally.ipynb ran: waits until it did `times` (a kernel has to start first), then for one too many.
const ran = () => (fs.existsSync(path.join(WORK_DIR, 'ran.txt')) ? fs.readFileSync(path.join(WORK_DIR, 'ran.txt'), 'utf8').length : 0);
async function hasRun(times) {
    for (let i = 0; i < 100 && ran() < times; i++) await sleep(100);
    await sleep(1500);
    assert(ran() === times, `the cell ran ${ran()} times, not ${times}`);
}
notebook('first', '1 + 1');
notebook('second', '2 + 2');
notebook('tally', 'with open("/work/ran.txt", "a") as f: f.write("x")');
notebook('slow', 'import time; time.sleep(6)');
notebook('nokernel', '3 + 3', { kernelspec: { name: 'gone', display_name: 'Gone', language: 'python' } });

const browser = await launch();
async function finish() {
    await browser.close();
    console.log(failed ? `${failed} failed; screenshots: ${ART}` : 'all passed');
    process.exit(failed ? 1 : 0);
}
const context = await browser.newContext({ viewport: { width: 1600, height: 900 } });
await context.request.get(`${URL}/lab`, { headers: { Authorization: `token ${TOKEN}` } });
const page = await context.newPage();
const errors = [];
page.on('pageerror', e => errors.push(String(e)));
await page.goto(`${URL}/lab/tree/first.ipynb`);
await until(page, 'the first notebook', inFront('first'), 60000);

await check(page, 'a terminal opens beside the notebook, wide enough', async () => {
    await page.locator('.jp-Notebook .jp-Cell >> visible=true').first().click();
    await page.keyboard.press('Control+Shift+L');
    await page.locator('.jp-LauncherCard[data-category="Other"], .jp-LauncherCard', { hasText: 'Terminal' }).first().click();
    const s = await until(page, 'a terminal', now => now.terminal);
    await agent('open_file', { file_path: 'first.ipynb' });
    const both = await until(page, 'the notebook and the terminal side by side', now => inFront('first')(now) && now.beside);
    assert(both.terminal.width >= MIN_WIDTH, `the terminal is ${both.terminal.width} px wide`);
    return `notebook ${both.width} px, chat ${s.terminal.width} px`;
});
if (failed) await finish(); // the rest needs it
await page.locator('.jp-Terminal').first().click();

for (const [what, name] of [['a notebook', 'second'], ['a notebook that is already open', 'first']]) {
    await check(page, `the agent opens ${what}: it comes to the front, and no key is lost`, async () => {
        const typed = await typeWhile(page, () => agent('open_file', { file_path: `${name}.ipynb` }));
        const s = await until(page, `${name} in front, beside the chat`, now => inFront(name)(now) && now.beside);
        assert(s.cells === 2 && s.focus === 'chat', `${s.cells} cells (of 2), the keyboard is in: ${s.focus}`);
        return typed;
    });
}
await check(page, 'the same after the sidebar was made wider: its edge is outside of it', async () => {
    const { terminal } = await screen(page);
    await page.mouse.move(terminal.left - 2, 450);
    await page.mouse.down();
    await page.mouse.move(terminal.left - 60, 450, { steps: 5 });
    await page.mouse.up();
    const wider = (await screen(page)).terminal.width;
    assert(wider > terminal.width, `the sidebar was not made wider: ${terminal.width} px, then ${wider} px`);
    await sleep(600);
    const typed = await typeWhile(page, () => agent('open_file', { file_path: 'second.ipynb' }));
    await until(page, 'second in front, beside the chat', now => inFront('second')(now) && now.beside && now.focus === 'chat');
    return `${wider} px, ${typed}`;
});
await check(page, 'the same while the researcher clicks in the chat', async () => {
    const click = async n => { if (n % 4 === 0) await page.locator('.jp-Terminal').first().click({ position: { x: 200, y: 300 } }); };
    const typed = await typeWhile(page, () => agent('open_file', { file_path: 'first.ipynb' }), click);
    await until(page, 'first in front, beside the chat', now => inFront('first')(now) && now.beside && now.focus === 'chat');
    return typed;
});
await check(page, 'the agent runs a notebook: once, and no key is lost', async () => {
    // Open first, with its kernel up: run_all_cells of jupyter-ai-tools 0.8.0 on a notebook that is not open yet
    // reports success and runs nothing.
    await agent('open_file', { file_path: 'tally.ipynb' });
    await until(page, 'tally with an idle kernel', now => inFront('tally')(now) && now.kernel === 'idle', 20000);
    const typed = await typeWhile(page, () => agent('run_all_cells', { file_path: 'tally.ipynb' }));
    const s = await until(page, 'tally in front, beside the chat', now => inFront('tally')(now) && now.beside);
    await hasRun(1);
    assert(s.cells === 2 && s.focus === 'chat', `${s.cells} cells (of 2), the keyboard is in: ${s.focus}`);
    return typed;
});
await check(page, 'a researcher who works in the notebook stays there', async () => {
    const { id } = await screen(page);
    await page.locator(`[id="${id}"] .jp-CodeCell .jp-InputPrompt`).first().click();
    await page.keyboard.press('Control+Enter');
    await hasRun(2);
    assert((await screen(page)).focus === 'notebook', `after Ctrl+Enter the keyboard is in: ${(await screen(page)).focus}`);
    await agent('open_file', { file_path: 'second.ipynb' });
    await page.waitForTimeout(2000);
    const s = await until(page, 'second in front', inFront('second'));
    assert(s.focus === 'notebook', `after the agent opened a notebook the keyboard is in: ${s.focus}`);
});
await check(page, 'a researcher who leaves the chat during a long run is not taken back', async () => {
    await page.locator('.jp-Terminal').first().click();
    await agent('open_file', { file_path: 'slow.ipynb' });
    await until(page, 'slow with an idle kernel', now => inFront('slow')(now) && now.kernel === 'idle', 20000);
    const run = agent('run_all_cells', { file_path: 'slow.ipynb' });
    await until(page, 'slow with a busy kernel', now => now.kernel === 'busy');
    await page.locator('.lm-MenuBar-itemLabel', { hasText: 'View' }).click();
    await page.locator('.lm-Menu-itemLabel', { hasText: 'Activate Command Palette' }).click();
    await page.keyboard.type('Activate Previous Tab', { delay: 20 });
    await sleep(700); // longer than a click counts as the reason for a focus move
    await page.keyboard.press('Enter');
    await sleep(700);
    const s = await screen(page);
    assert(s.kernel !== 'busy' || !inFront('slow')(s), `still slow in front: the command did not run: ${JSON.stringify(s)}`);
    assert(s.focus !== 'chat', 'the keyboard went back to the chat');
    await run;
    await sleep(1500);
    assert((await screen(page)).focus !== 'chat', 'the keyboard went back to the chat when the run ended');
});
await check(page, 'a shortcut of JupyterLab takes the researcher out of the chat', async () => {
    await page.locator('.jp-Terminal').first().click();
    await sleep(600); // longer than a click counts as the reason for a focus move
    const before = (await screen(page)).front[0];
    await page.keyboard.press('Control+Shift+BracketRight');
    await sleep(700);
    const s = await screen(page);
    assert(s.front[0] !== before && s.focus !== 'chat', `in front: ${before}, then ${s.front[0]}; the keyboard is in: ${s.focus}`);
});
await check(page, 'a question that JupyterLab asks keeps the keyboard', async () => {
    await page.locator('.jp-Terminal').first().click();
    await agent('open_file', { file_path: 'nokernel.ipynb' });
    await until(page, 'the kernel question', now => now.focus === 'dialog');
    await page.waitForTimeout(1500);
    assert((await screen(page)).focus === 'dialog', `the keyboard is in: ${(await screen(page)).focus}`);
    await page.locator('.jp-Dialog button', { hasText: 'No Kernel' }).click();
});
await check(page, 'the layout is there again after a reload', async () => {
    await page.waitForTimeout(2000); // JupyterLab saves it a second after the last change
    await page.reload();
    const s = await until(page, 'a notebook and the terminal side by side', now => now.beside, 60000);
    assert(s.terminal.width >= MIN_WIDTH, `the terminal is ${s.terminal.width} px wide`);
});
await check(page, 'no error in the page', async () => assert(errors.length === 0, `${errors.length}: ${errors[0]}`));

await finish();
