#!/usr/bin/env node
// The chat beside the notebook, for a researcher who writes to the agent. Started by chat_sidebar.sh.
//
// What the researcher types goes to `cat` in the terminal and comes back as a file, so a lost key is seen.
import fs from 'node:fs';
import path from 'node:path';
import { agent, asked, assert, check, failures, finish, hasRun, inFront, notebook, openLab, openTerminal, screen, sleep, until, WORK_DIR } from './chat_common.mjs';

const MIN_WIDTH = 560; // config/custom/custom.css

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

notebook('second', '2 + 2');
notebook('tally', 'with open("/work/ran.txt", "a") as f: f.write("x")');
notebook('slow', 'import time; time.sleep(6)');
notebook('nokernel', '3 + 3', { kernelspec: { name: 'gone', display_name: 'Gone', language: 'python' } });

const page = await openLab();
await check(page, 'a terminal opens beside the notebook, wide enough', async () => {
    const s = await openTerminal(page);
    await agent('open_file', { file_path: 'first.ipynb' });
    const both = await until(page, 'the notebook and the terminal side by side', now => inFront('first')(now) && now.beside);
    assert(both.terminal.width >= MIN_WIDTH, `the terminal is ${both.terminal.width} px wide`);
    return `notebook ${both.width} px, chat ${s.terminal.width} px`;
});
if (failures()) await finish(page); // the rest needs it
await check(page, 'JupyterLab does not ask about news over the chat', async () => {
    await sleep(3000); // it asks as soon as it is up
    const says = await page.locator('.Toastify__toast').allInnerTexts();
    assert(says.length === 0, `it says: ${says.join('; ')}`);
    assert(asked.length === 0, `it looks for news or updates: ${asked}`);
});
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
await finish(page);
