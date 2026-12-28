#!/usr/bin/env node
// The chat beside the notebook, for a researcher who types in a cell of the notebook that the agent runs. Started by
// chat_sidebar.sh.
import { agent, assert, check, finish, inFront, notebook, openLab, screen, sleep, typeInCellWhile, until, written } from './chat_common.mjs';

const writes = file => `with open("/work/${file}", "a") as f: f.write("x")`;
notebook('both', [writes('one.txt'), writes('two.txt'), `import time; time.sleep(3)\n${writes('slow.txt')}`]);
notebook('other', writes('other.txt'));
notebook('fails', ['raise ValueError("no")', '2', '3']);
const count = file => written(file).length;
async function ranOnce(file, before) {
    for (let i = 0; i < 100 && count(file) === before; i++) await sleep(100);
    assert(count(file) === before + 1, `the cell of ${file} ran ${count(file) - before} times`);
}

const page = await openLab();
const open = async name => {
    await agent('open_file', { file_path: `${name}.ipynb` });
    await until(page, `${name} with an idle kernel`, now => inFront(name)(now) && now.kernel === 'idle', 20000);
};
await open('other');
await open('fails');
await open('both');

await check(page, 'the agent runs all cells of the notebook that the researcher types in: no key is lost', async () => {
    const before = [count('one.txt'), count('slow.txt')];
    const typed = await typeInCellWhile(page, () => agent('run_all_cells', { file_path: 'both.ipynb' }));
    await ranOnce('slow.txt', before[1]);
    await ranOnce('one.txt', before[0]);
    return typed;
});
await check(page, 'the same in a text cell, which the run would close', async () => {
    const before = count('slow.txt');
    await page.locator(`[id="${(await screen(page)).id}"] .jp-MarkdownCell`).first().dblclick();
    const typed = await typeInCellWhile(page, () => agent('run_all_cells', { file_path: 'both.ipynb' }), '.jp-MarkdownCell');
    await ranOnce('slow.txt', before);
    return typed;
});
await check(page, 'the same in a notebook whose first cell fails', async () => {
    await page.locator('#jp-main-dock-panel .lm-TabBar-tab', { hasText: 'fails.ipynb' }).click();
    await until(page, 'the notebook that fails', inFront('fails'));
    const typed = await typeInCellWhile(page, () => agent('run_all_cells', { file_path: 'fails.ipynb' }));
    await page.locator('#jp-main-dock-panel .lm-TabBar-tab', { hasText: 'both.ipynb' }).click();
    await until(page, 'both.ipynb', inFront('both'));
    return typed;
});
await check(page, 'a cell that the agent selects stays selected: its next command may be about that one', async () => {
    const { id } = await screen(page);
    await page.locator(`[id="${id}"] .jp-CodeCell .cm-content`).first().click();
    await agent('execute_command', { command_id: 'notebook:move-cursor-down' });
    const active = await page.evaluate(i => [...document.getElementById(i).querySelectorAll('.jp-Cell')].findIndex(cell => cell.classList.contains('jp-mod-active')), id);
    assert(active === 2, `the active cell is number ${active}, not 2`);
});
for (const [what, cell_id, file] of [['the cell', 'code', 'one.txt'], ['another cell of the notebook', 'code1', 'two.txt']]) {
    await check(page, `the agent runs ${what} that the researcher types in: no key is lost`, async () => {
        const before = count(file);
        const typed = await typeInCellWhile(page, () => agent('run_cell', { file_path: 'both.ipynb', cell_id }));
        await ranOnce(file, before);
        return typed;
    });
}
await check(page, 'the agent runs a cell of another notebook: no key is lost', async () => {
    const before = count('other.txt');
    const typed = await typeInCellWhile(page, () => agent('run_cell', { file_path: 'other.ipynb', cell_id: 'code' }));
    await ranOnce('other.txt', before);
    return typed;
});
await check(page, 'a researcher who leaves the cell during a run is not taken back', async () => {
    const editor = page.locator(`[id="${(await screen(page)).id}"] .jp-CodeCell .cm-content`).first();
    const mode = () => page.evaluate(() => (document.activeElement.closest('.cm-editor') ? 'cell' : document.activeElement.closest('.jp-Notebook') ? 'notebook' : 'elsewhere'));
    for (const key of ['Escape', 'Shift+Enter']) {
        await editor.click();
        await sleep(600); // longer than a click counts as the reason for a focus move
        const before = count('slow.txt');
        const run = agent('run_all_cells', { file_path: 'both.ipynb' });
        await until(page, 'a busy kernel', now => now.kernel === 'busy');
        assert(await mode() === 'cell', `the run took the keyboard out of the cell: it is in the ${await mode()}`);
        await page.keyboard.press(key);
        await sleep(700);
        assert(await mode() === 'notebook', `after ${key} the keyboard is in the ${await mode()}`);
        await run;
        await ranOnce('slow.txt', before);
        assert(await mode() === 'notebook', `after ${key} and the end of the run the keyboard is in the ${await mode()}`);
    }
});
await finish(page);
