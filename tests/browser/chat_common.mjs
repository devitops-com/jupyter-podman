// What the tests of the chat beside the notebook have in common: JupyterLab in a browser, which is the researcher, and
// agent(), a call of an MCP tool of the server, as the agent makes it. chat_sidebar.sh makes the container.
import { chromium } from 'playwright';
import { execFile } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const { URL, TOKEN, CONTAINER } = process.env;
export const { WORK_DIR } = process.env;
const ART = path.resolve(import.meta.dirname, 'artifacts', `${path.basename(process.argv[1], '.mjs')}-${new Date().toISOString().replace(/[:.]/g, '-').slice(0, 19)}`);
fs.mkdirSync(ART, { recursive: true });

export const assert = (ok, message) => { if (!ok) throw new Error(message); };
export const sleep = ms => new Promise(done => setTimeout(done, ms));
export async function check(page, name, test) {
    try {
        console.log(`ok    ${name}${await test().then(info => (info ? ` (${info})` : ''))}`);
    } catch (e) {
        failed++;
        console.log(`FAIL  ${name}\n        ${e.message.split('\n')[0]}`);
    }
    await page.screenshot({ path: path.join(ART, `${name.replace(/\W+/g, '-')}.png`) });
}

// A title and a code cell for each source; the ids of these are code, code1, code2...
export function notebook(name, source, metadata = { kernelspec: { name: 'python3', display_name: 'Python 3 (ipykernel)', language: 'python' } }) {
    const cells = [
        { cell_type: 'markdown', metadata: {}, id: 'title', source: `# ${name}` },
        ...[source].flat().map((text, i) => ({ cell_type: 'code', metadata: {}, id: `code${i || ''}`, source: text, outputs: [], execution_count: null })),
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
export const agent = (tool, args) => new Promise((done, fail) => {
    const child = execFile('podman', ['exec', '-i', CONTAINER, '/opt/venv/bin/python', '-', tool, JSON.stringify(args)], (error, out, err) => {
        if (error) return fail(new Error(`${tool}: ${err.trim().split('\n').pop()}`));
        // create_notebook answers with a sentence, the others with JSON.
        return /^Success|"success": ?true/.test(out) ? done() : fail(new Error(`${tool}: ${out.trim()}`));
    });
    child.stdin.end(CALL);
});

// What the researcher sees: the notebooks in front (more than one in a split), the terminal, and where the keyboard is.
// By the tabs, not by what is visible: the browser counts a notebook in a background tab as visible.
export const screen = page => page.evaluate(() => {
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
export async function until(page, what, test, timeout = 8000) {
    const end = Date.now() + timeout;
    let now;
    while (Date.now() < end) { now = await screen(page); if (test(now)) return now; await sleep(100); }
    throw new Error(`not seen: ${what}; the screen: ${JSON.stringify(now)}`);
}
export const inFront = name => s => s.front.length === 1 && s.front[0] === name && s.cells > 0;

// How often the cell of tally.ipynb ran: waits until it did `times` (a kernel has to start first), then for one too many.
export const written = file => (fs.existsSync(path.join(WORK_DIR, file)) ? fs.readFileSync(path.join(WORK_DIR, file), 'utf8') : '');
export const ran = () => written('ran.txt').length;
export async function hasRun(times) {
    for (let i = 0; i < 100 && ran() < times; i++) await sleep(100);
    await sleep(1500);
    assert(ran() === times, `the cell ran ${ran()} times, not ${times}`);
}

async function launch() {
    const ways = [{}, { channel: 'chrome' }, { executablePath: '/usr/bin/chromium' }, ...(process.env.CHROME ? [{ executablePath: process.env.CHROME }] : [])];
    const errors = [];
    for (const way of ways) {
        try { return await chromium.launch(way); } catch (e) { errors.push(e.message.split('\n')[0]); }
    }
    throw new Error(`no browser: ${errors.join('; ')}`);
}

// The researcher types into the first code cell (or `cell`) of the notebook in front, or into the text file, from before the agent acts until well after.
// It gets the text as a comment, and every other key would show: as a cell too many, or in another notebook.
export async function typeInCellWhile(page, act, cell = '.jp-CodeCell') {
    const { id, cells } = await screen(page);
    const editor = page.locator(`[id="${id}"] ${cell} .cm-content, [id="${id}"] .jp-FileEditor .cm-content`).first();
    await editor.click();
    await page.keyboard.press('Control+End');
    await page.keyboard.type('\n# ');
    await sleep(600); // longer than a click counts as the reason for a focus move
    let acting = true;
    let end = Infinity;
    const acted = act().finally(() => { acting = false; end = Date.now() + 2500; });
    acted.catch(() => undefined);
    let text = '';
    while (acting || Date.now() < end) {
        const next = 'add a bar and dd xx '[text.length % 20];
        await page.keyboard.type(next);
        text += next;
        await sleep(40);
    }
    await acted;
    const s = await screen(page);
    const last = (await editor.innerText()).split('\n').pop();
    assert(s.id === id, `in front is ${s.front[0]}, not the notebook that the researcher types in`);
    assert(s.cells === cells, `${s.cells} cells (of ${cells})`);
    assert(last.trimEnd() === `# ${text}`.trimEnd(), `of ${text.trimEnd().length} characters typed, ${last.trimEnd().length - 2} reached the cell`);
    return `${text.length} characters typed`;
}

// JupyterLab with first.ipynb, and a terminal beside it. finish() ends the test.
notebook('first', '1 + 1');
const browser = await launch();
const errors = [];
export const asked = []; // JupyterLab's requests for news and updates
let failed = 0;
export const failures = () => failed;
export async function finish(page) {
    await check(page, 'no error in the page', async () => assert(errors.length === 0, `${errors.length}: ${errors[0]}`));
    await browser.close();
    console.log(failed ? `${failed} failed; screenshots: ${ART}` : 'all passed');
    process.exit(failed ? 1 : 0);
}
export async function openLab() {
    const context = await browser.newContext({ viewport: { width: 1600, height: 900 } });
    await context.request.get(`${URL}/lab`, { headers: { Authorization: `token ${TOKEN}` } });
    const page = await context.newPage();
    page.on('pageerror', e => errors.push(String(e)));
    // JupyterLab catches what an extension throws in a listener, and writes it to the console.
    page.on('console', m => { if (m.type() === 'error' && m.text().includes('jupyter-podman-chat-focus')) errors.push(m.text()); });
    page.on('request', r => { if (/\/lab\/api\/(news|update)/.test(r.url())) asked.push(r.url()); });
    await page.goto(`${URL}/lab/tree/first.ipynb`);
    await until(page, 'the first notebook', inFront('first'), 60000);
    return page;
}
export async function openTerminal(page) {
    await page.locator('.jp-Notebook .jp-Cell >> visible=true').first().click();
    await page.keyboard.press('Control+Shift+L');
    await page.locator('.jp-LauncherCard', { hasText: 'Terminal' }).first().click();
    return until(page, 'a terminal', now => now.terminal);
}
