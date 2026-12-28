#!/usr/bin/env node
// The chat beside the notebook, for a researcher who types in a cell while the agent works. Started by chat_sidebar.sh.
import fs from 'node:fs';
import path from 'node:path';
import { agent, assert, check, finish, hasRun, inFront, notebook, openLab, openTerminal, ran, screen, sleep, until, WORK_DIR, written } from './chat_common.mjs';

// The researcher types into the code cell in front, or into the text file, from before the agent acts until well after.
// It gets the text as a comment, and every other key would show: as a cell too many, or in another notebook.
async function typeInCellWhile(page, act) {
    const { id, cells } = await screen(page);
    const editor = page.locator(`[id="${id}"] .jp-CodeCell .cm-content, [id="${id}"] .jp-FileEditor .cm-content`).first();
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
const tabs = page => page.evaluate(() => [...document.querySelectorAll('#jp-main-dock-panel .lm-TabBar-tab')].map(tab => tab.textContent.trim().replace('.ipynb', '')));

notebook('second', '2 + 2');
fs.writeFileSync(path.join(WORK_DIR, 'notes.txt'), 'notes\n');
notebook('tally', 'with open("/work/ran.txt", "a") as f: f.write("x")');
notebook('mine', 'with open("/work/mine-ran.txt", "a") as f: f.write("x")');

const page = await openLab();
await openTerminal(page);
await check(page, 'the agent opens a notebook while the researcher types in a cell: it opens in the background, and no key is lost', async () => {
    await agent('open_file', { file_path: 'mine.ipynb' });
    await until(page, 'mine with an idle kernel', now => inFront('mine')(now) && now.kernel === 'idle', 20000);
    const typed = await typeInCellWhile(page, () => agent('create_notebook', { file_path: 'made.ipynb' }));
    assert((await tabs(page)).includes('made'), `no tab of the new notebook: ${await tabs(page)}`);
    const again = await typeInCellWhile(page, () => agent('open_file', { file_path: 'made.ipynb' }));
    return `${typed}, then ${again} with one that is already open`;
});
await check(page, 'the agent runs a notebook in the background: that one, and not the one the researcher types in', async () => {
    const before = ran();
    await typeInCellWhile(page, () => agent('open_file', { file_path: 'tally.ipynb' })); // and its kernel starts
    const typed = await typeInCellWhile(page, () => agent('run_all_cells', { file_path: 'tally.ipynb' }));
    await hasRun(before + 1);
    assert(written('mine-ran.txt') === '', 'the notebook that the researcher types in ran');
    return typed;
});
await check(page, "a researcher's own run is of their own notebook, also after that", async () => {
    const before = ran();
    await page.keyboard.press('Control+Enter');
    for (let i = 0; i < 50 && written('mine-ran.txt') === ''; i++) await sleep(100);
    await hasRun(before);
    assert(written('mine-ran.txt') === 'x', `the researcher's cell ran ${written('mine-ran.txt').length} times`);
});
const mineRan = () => written('mine-ran.txt').length;
const runInFront = { command_id: 'notebook:run-all-cells' }; // what an agent sends that does not say which one
await check(page, 'what the agent only asks, or fails to open, changes nothing for the researcher', () => typeInCellWhile(page, async () => {
    await agent('open_file', { file_path: 'tally.ipynb' });
    await agent('execute_command', { command_id: 'jupyterlab-ai-commands:get-notebook-info' });
    await agent('execute_command', { command_id: 'jupyterlab-ai-commands:list-kernels' });
    await agent('execute_command', { command_id: 'docmanager:save-all' });
    await agent('open_file', { file_path: 'nowhere.ipynb' }).then(() => { throw new Error('nowhere.ipynb opened'); }, () => undefined);
    await agent('open_file', { file_path: 'notes.txt' });
}));
await check(page, 'the agent runs what it opened last, also after the researcher went to the chat', async () => {
    const [tally, mine] = [ran(), mineRan()];
    await page.locator('.jp-Terminal').first().click();
    await sleep(6000); // an agent thinks
    await agent('execute_command', runInFront);
    await hasRun(tally + 1);
    assert(mineRan() === mine, "the researcher's notebook ran");
});
await check(page, 'a notebook that the researcher brings to the front is the one in front, for the agent too', async () => {
    const [tally, mine] = [ran(), mineRan()];
    for (const name of ['made', 'mine']) {
        await page.locator('#jp-main-dock-panel .lm-TabBar-tab', { hasText: `${name}.ipynb` }).click();
        await until(page, `${name} in front`, now => now.front[0] === name);
        await sleep(300);
    }
    await agent('execute_command', runInFront);
    for (let i = 0; i < 50 && mineRan() === mine; i++) await sleep(100);
    await hasRun(tally);
    assert(mineRan() === mine + 1, `mine.ipynb ran ${mineRan() - mine} times`);
});
await check(page, 'a command of the agent that takes no notebook brings the one it opened to the front first', async () => {
    const { id } = await screen(page);
    await page.locator(`[id="${id}"] .jp-CodeCell .cm-content`).first().click();
    await sleep(600);
    await agent('open_file', { file_path: 'second.ipynb' });
    assert((await screen(page)).id === id, 'the notebook did not open in the background');
    await agent('execute_command', { command_id: 'application:close' });
    await sleep(1000);
    const open = await tabs(page);
    assert(open.includes('mine') && !open.includes('second'), `the agent closed the wrong one; still open: ${open}`);
});
await check(page, 'the same while the researcher types in a text file', async () => {
    await page.locator('.jp-Terminal').first().click();
    await sleep(600);
    await agent('open_file', { file_path: 'notes.txt' });
    await until(page, 'the text file', now => now.front[0] === 'notes.txt');
    return typeInCellWhile(page, () => agent('open_file', { file_path: 'tally.ipynb' }));
});
await check(page, 'a researcher who left the cell for the chat: the notebook comes to the front', async () => {
    await page.locator('.jp-Terminal').first().click();
    await sleep(600);
    await agent('open_file', { file_path: 'made.ipynb' });
    const s = await until(page, 'made in front, beside the chat', now => now.front[0] === 'made' && now.beside);
    assert(s.focus === 'chat', `the keyboard is in: ${s.focus}`);
});
await finish(page);
