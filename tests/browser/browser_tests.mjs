#!/usr/bin/env node
// Browser-feature tests for the jupyter-ai-runner JupyterLab stack.
//
// Drives the real JupyterLab UI in headless Chromium and asserts the behaviors
// this container depends on. Every scenario captures console messages, uncaught
// page errors, and failed requests automatically (the class of bug that is
// otherwise invisible from the server side — e.g. an unguarded
// crypto.randomUUID() crash on non-secure origins).
//
// Usage:   node browser_tests.mjs [--explore]
// Env:     URL       (default http://localhost:8888)
//          WORK_DIR  host work dir (default ../../work)
//          TOKEN     the server's token, where it asks for one
//
// Scenarios:
//   S1 load-health        page loads clean; origin secure-context status;
//                         federation-warning inventory
//   S2 cell-run           type + Shift+Enter; output appears; indicator probe
//   S3 kernel-restart     restart kernel; indicator recovers; notebook responsive
//   S4 output-persist     executed output lands back in the .ipynb on disk
//   S5 restart-twice      two back-to-back kernel restarts; indicator must
//                         recover after each (upstream #335-family repro)
//
// --explore: dumps DOM selector candidates + screenshots instead of asserting,
// for (re)discovering JupyterLab 4.7 internals.
import { chromium } from 'playwright';
import fs from 'node:fs';
import path from 'node:path';

const URL = (process.env.URL || 'http://localhost:8888').replace(/\/+$/, '');
const WORK_DIR = process.env.WORK_DIR || path.resolve(import.meta.dirname, '../../work');
const TOKEN = process.env.TOKEN || '';
const EXPLORE = process.argv.includes('--explore');
const TS = new Date().toISOString().replace(/[:.]/g, '-').slice(0, 19);
const ART = path.resolve(import.meta.dirname, 'artifacts', TS);
fs.mkdirSync(ART, { recursive: true });

const results = [];
const consoleLog = [];
const pageErrors = [];

const T0 = Date.now();
const stamp = () => `+${((Date.now() - T0) / 1000).toFixed(1)}s`;
const log = (...a) => { const s = `${stamp()} ${a.join(' ')}`; console.log(s); consoleLog.push(s); };
const assert = (c, m) => { if (!c) throw new Error(m); };
const shot = (p, name) => p.screenshot({ path: path.join(ART, name) });

async function launch() {
    const tries = [
        { name: 'bundled chromium', opts: {} },
        { name: 'system google-chrome', opts: { channel: 'chrome' } },
        { name: 'system chromium', opts: { executablePath: '/usr/bin/chromium' } },
    ];
    let lastErr;
    for (const t of tries) {
        try {
            const b = await chromium.launch({ headless: true, ...t.opts });
            log(`browser: ${t.name}`);
            return b;
        } catch (e) { lastErr = e; }
    }
    throw lastErr;
}

function attachCapture(page, tag) {
    page.on('console', (m) => consoleLog.push(`${stamp()} [console:${m.type()}:${tag}] ${m.text().slice(0, 500)}`));
    page.on('pageerror', (e) => { const s = String(e).slice(0, 500); pageErrors.push(s); consoleLog.push(`${stamp()} [pageerror:${tag}] ${s}`); });
    page.on('requestfailed', (r) => consoleLog.push(`${stamp()} [requestfailed:${tag}] ${r.url().slice(0, 200)} ${r.failure()?.errorText ?? ''}`));
}

async function scenario(page, name, fn) {
    const t0 = Date.now();
    try {
        const info = await fn();
        results.push({ name, ok: true, ms: Date.now() - t0, info: info ?? '' });
        log(`PASS  ${name}${info ? ' — ' + info : ''}`);
    } catch (e) {
        results.push({ name, ok: false, ms: Date.now() - t0, error: e.message });
        log(`FAIL  ${name} — ${e.message.split('\n')[0]}`);
        // Evidence for the next debug round: screenshot + DOM state at failure.
        try { await shot(page, `fail-${name.toLowerCase().replace(/\W+/g, '-')}.png`); } catch {}
        try {
            const d = await page.evaluate(() => ({
                title: document.title,
                tabs: [...document.querySelectorAll('.lm-TabBar-tab')]
                    .map((t) => `${(t.textContent || '').trim().slice(0, 32)}${t.classList.contains('lm-mod-active') ? ' [active]' : ''}`),
                cells: document.querySelectorAll('.jp-Cell').length,
                codeCells: document.querySelectorAll('.jp-CodeCell').length,
                visibleCodeCells: [...document.querySelectorAll('.jp-CodeCell')].filter((c) => c.getClientRects().length > 0).length,
            }));
            log(`  diag: ${JSON.stringify(d)}`);
        } catch {}
    }
}

// --- scratch notebook -------------------------------------------------------
function writeScratch(tag = Date.now()) {
    const name = `browser-test-${tag}.ipynb`;
    const nb = {
        cells: [{
            cell_type: 'code', execution_count: null, id: crypto.randomUUID(),
            metadata: {}, outputs: [], source: '',
        }],
        metadata: {
            kernelspec: { display_name: 'Python 3 (ipykernel)', language: 'python', name: 'python3' },
            language_info: { name: 'python' },
        },
        nbformat: 4, nbformat_minor: 5,
    };
    fs.writeFileSync(path.join(WORK_DIR, name), JSON.stringify(nb, null, 1));
    return name;
}

// --- helpers ----------------------------------------------------------------
// The tree-URL document and auto-restored zombie tabs race for activation, and
// waitForSelector's default visible-state wait then sees zero visible cells
// (background tabs stay mounted but hidden — a 60s timeout with everything
// connected server-side). Activate the scratch tab explicitly so every
// scenario also targets the right document, never a restored zombie one.
async function ensureScratchActive(page, scratch, timeout = 45000) {
    const stem = scratch.replace(/\.ipynb$/, '');
    const tab = page.locator('.lm-TabBar-tab', { hasText: stem }).first();
    await tab.waitFor({ state: 'attached', timeout });
    const active = await tab.evaluate((el) => el.classList.contains('lm-mod-active'));
    if (!active) {
        await tab.click();
        await page.waitForTimeout(1000);
    }
    await page.locator('.jp-CodeCell .cm-content >> visible=true').first().waitFor({ timeout: 30000 });
    await page.waitForTimeout(1500); // let the kernel session settle
}

async function dumpStatusCandidates(page) {
    return page.evaluate(() => {
        const els = [...document.querySelectorAll('[class*="tatus"], [class*="ndicator"], [data-method*="ernel"], [class*="ernel"]')];
        return els.slice(0, 15).map((e) => ({
            tag: e.tagName,
            cls: (e.className?.baseVal ?? e.className ?? '').toString().slice(0, 90),
            txt: (e.textContent || '').trim().slice(0, 30),
        }));
    });
}

async function indicatorState(page) {
    // JupyterLab 4.7: .jp-Notebook-ExecutionIndicator carries
    // "Kernel status: Idle|Busy" in title/text.
    return page.evaluate(() => {
        const el = document.querySelector('.jp-Notebook-ExecutionIndicator');
        if (!el) return { found: false, state: 'not-found', raw: '' };
        const s = (el.getAttribute('title') || el.textContent || '').trim();
        return {
            found: true,
            state: /busy/i.test(s) ? 'busy' : /idle/i.test(s) ? 'idle' : 'unknown',
            raw: s.slice(0, 60),
        };
    });
}

async function waitIndicator(page, want, timeout = 60000) {
    await page.waitForFunction(
        (w) => {
            const el = document.querySelector('.jp-Notebook-ExecutionIndicator');
            if (!el) return false;
            const s = el.getAttribute('title') || el.textContent || '';
            return w === 'idle' ? /idle/i.test(s) : /busy/i.test(s);
        },
        want, { timeout },
    );
}

async function cellBusyMarkers(page) {
    // Per-cell "execution in progress" markers (JupyterLab prompt `[*]:`,
    // class .jp-InputPrompt). These live in the shared room state, so a wedged
    // room makes EVERY client render all cells busy on open while the kernel
    // status indicator still says Idle — the two signals disagree. Scope to
    // Playwright-visible prompts: background tabs stay mounted in the DOM and
    // keep layout rects even under content-visibility:hidden, so a raw
    // getClientRects() filter over-counts; `>> visible=true` is the honest
    // "actually rendered" test.
    const prompts = page.locator('.jp-Cell .jp-InputPrompt >> visible=true');
    const n = await prompts.count();
    let stuck = 0;
    for (let i = 0; i < n; i++) {
        if (/\[\*\]/.test(await prompts.nth(i).textContent() || '')) stuck++;
    }
    return stuck;
}

async function runCellAndWaitOutput(page, code, expect, timeout = 60000) {
    // Scope to the VISIBLE (active) document: JupyterLab keeps background
    // document tabs mounted, and zombie server-side sessions get auto-restored
    // as extra tabs, so bare '.jp-Cell' selectors hit hidden cells.
    await page.locator('.jp-CodeCell .cm-content >> visible=true').first().click();
    await page.keyboard.press('Control+a');
    await page.keyboard.type(code);
    await page.keyboard.press('Shift+Enter');
    await page.waitForFunction(
        (exp) => {
            const outs = [...document.querySelectorAll('.jp-Cell .jp-OutputArea-output')];
            return outs.some((o) => o.textContent.includes(exp));
        },
        expect, { timeout },
    );
}

// --- scenarios ---------------------------------------------------------------
async function s1LoadHealth(page) {
    await page.goto(`${URL}/lab`, { waitUntil: 'domcontentloaded', timeout: 60000 });
    await page.waitForTimeout(8000);
    const env = await page.evaluate(() => ({
        origin: location.origin,
        secure: window.isSecureContext,
        hasRandomUUID: typeof crypto?.randomUUID === 'function',
        title: document.title,
    }));
    log(`  origin=${env.origin} secureContext=${env.secure} crypto.randomUUID=${env.hasRandomUUID} title="${env.title}"`);
    await shot(page, 's1-lab.png');
    if (!env.secure || !env.hasRandomUUID) {
        log('  WARNING: non-secure origin — cell execution crashes (JSD calls crypto.randomUUID unguarded). Browse via http://localhost:8888');
    }
    const fed = consoleLog.filter((l) => l.includes('[console:warning') && l.includes('Unsatisfied version'));
    const errs = consoleLog.filter((l) => l.startsWith('[console:error') || l.startsWith('[pageerror'));
    for (const f of [...new Set(fed.map((l) => l.replace(/^.*Unsatisfied version /, 'Unsatisfied: ').slice(0, 140)))]) log('  federation: ' + f);
    assert(pageErrors.length === 0, `${pageErrors.length} uncaught page errors: ${pageErrors[0]?.slice(0, 200)}`);
    return `secure=${env.secure ? 'yes' : 'NO'}, pageErrors=0, consoleErrors=${errs.length}, federationWarnings=${fed.length}`;
}

async function s2CellRun(page, scratch) {
    await page.goto(`${URL}/lab/tree/${encodeURIComponent(scratch)}`, { waitUntil: 'domcontentloaded', timeout: 60000 });
    await ensureScratchActive(page, scratch);
    await runCellAndWaitOutput(page, 'print(6*7)', '42');
    await waitIndicator(page, 'idle', 20000);
    const st = await indicatorState(page);
    log(`  indicator after run: ${JSON.stringify(st)}`);
    const markers = await cellBusyMarkers(page);
    assert(markers === 0, `${markers} cell(s) stuck with a stale [*] execution marker while idle`);
    await shot(page, 's2-cell-run.png');
    return `output "42" rendered; indicator ${st.state}`;
}

async function s3KernelRestart(page, scratch) {
    await ensureScratchActive(page, scratch);
    // Trigger restart in-page (session lookup + REST with xsrf), palette fallback.
    const trig = await page.evaluate(async (p) => {
        const out = { path: p };
        try {
            const sess = await (await fetch('/api/sessions')).json();
            const s = (sess || []).find((x) => x.path === p);
            out.kernelId = s?.kernel?.id ?? null;
            if (!out.kernelId) return { ...out, err: 'no kernel for path' };
            const m = document.cookie.match(/_xsrf=([^;]+)/);
            const xsrf = m ? decodeURIComponent(m[1]) : '';
            const r = await fetch(`/api/kernels/${out.kernelId}/restart`, {
                method: 'POST', credentials: 'include',
                headers: xsrf ? { 'X-XSRFToken': xsrf } : {},
            });
            out.restartStatus = r.status;
            return out;
        } catch (e) { return { ...out, err: String(e) }; }
    }, scratch);
    log(`  restart trigger: ${JSON.stringify(trig)}`);
    if (trig.restartStatus !== 202 && trig.restartStatus !== 204 && trig.restartStatus !== 200) {
        // Fallback: command palette
        log('  REST restart not accepted — trying command palette');
        await page.keyboard.press('Control+Shift+C');
        const pal = page.locator('input.lm-CommandPalette-input, .lm-CommandPalette-input').first();
        await pal.waitFor({ timeout: 15000 });
        await pal.pressSequentially('Restart Kernel', { delay: 30 });
        await page.waitForTimeout(800);
        await page.keyboard.press('Enter');
    }
    // The indicator must come back to idle and the notebook must stay usable.
    await page.waitForTimeout(3000);
    await shot(page, 's3-after-restart.png');
    try {
        await waitIndicator(page, 'idle', 60000);
    } catch {
        const st = await indicatorState(page);
        throw new Error(`indicator never returned to idle within 60s (state: ${JSON.stringify(st)}) — stuck-restart bug`);
    }
    // Responsive check: run a cell again (fresh kernel -> count restarts).
    await runCellAndWaitOutput(page, 'print(2+2)', '4', 60000);
    await waitIndicator(page, 'idle', 20000);
    const st2 = await indicatorState(page);
    const m2 = await cellBusyMarkers(page);
    assert(m2 === 0, `${m2} cell(s) stuck with a stale [*] execution marker after restart`);
    await shot(page, 's3-recovered.png');
    return `restart HTTP ${trig.restartStatus ?? 'palette'}; re-run OK; indicator ${st2.state}`;
}

async function s4OutputPersist(page, scratch) {
    const file = path.join(WORK_DIR, scratch);
    // Self-contained: run our own cell so this scenario never cascades off S2.
    await ensureScratchActive(page, scratch);
    await runCellAndWaitOutput(page, 'print(40+2)', '42');
    // Give the room a save (JSD autosave or explicit Ctrl+S), then poll the disk.
    await page.keyboard.press('Control+s');
    let persisted = false;
    for (let i = 0; i < 30; i++) {
        await page.waitForTimeout(1000);
        const txt = fs.readFileSync(file, 'utf8');
        if (txt.includes('42') && txt.includes('print(40+2)')) { persisted = true; break; }
    }
    assert(persisted, 'executed output/cell never landed back in the .ipynb on disk within 30s');
    const nb = JSON.parse(fs.readFileSync(file, 'utf8'));
    const outs = nb.cells.flatMap((c) => c.outputs || []);
    return `output persisted (outputs on disk: ${outs.length})`;
}

async function restartKernel(page, path) {
    return page.evaluate(async (p) => {
        const sess = await (await fetch('/api/sessions')).json();
        const s = (sess || []).find((x) => x.path === p);
        if (!s) return { err: `no session for ${p}` };
        const m = document.cookie.match(/_xsrf=([^;]+)/);
        const xsrf = m ? decodeURIComponent(m[1]) : '';
        const r = await fetch(`/api/kernels/${s.kernel.id}/restart`, {
            method: 'POST', credentials: 'include',
            headers: xsrf ? { 'X-XSRFToken': xsrf } : {},
        });
        return { kernelId: s.kernel.id, status: r.status };
    }, path);
}

async function s5RestartTwice(page, scratch) {
    await ensureScratchActive(page, scratch);
    const notes = [];
    for (let i = 1; i <= 2; i++) {
        const t = await restartKernel(page, scratch);
        let state;
        try {
            await waitIndicator(page, 'idle', 20000);
            state = 'idle';
        } catch {
            state = 'STUCK-BUSY';
        }
        notes.push(`restart#${i} HTTP ${t.status} -> indicator ${state}`);
        log(`  ${notes[notes.length - 1]}`);
        if (state !== 'idle') {
            const st = await indicatorState(page);
            throw new Error(
                `kernel indicator stuck after restart #${i} (${JSON.stringify(st)}) while the server kernel is idle — room does not react to kernel restart (upstream #335 family)`,
            );
        }
        const m = await cellBusyMarkers(page);
        assert(m === 0, `${m} cell(s) stuck with a stale [*] execution marker after restart #${i}`);
    }
    return notes.join('; ');
}

// --- explore ------------------------------------------------------------------
async function explore(page, scratch) {
    await page.goto(`${URL}/lab`, { waitUntil: 'domcontentloaded', timeout: 60000 });
    await page.waitForTimeout(6000);
    await shot(page, 'explore-lab.png');
    await page.goto(`${URL}/lab/tree/${encodeURIComponent(scratch)}`, { waitUntil: 'domcontentloaded', timeout: 60000 });
    await page.waitForSelector('.jp-Cell', { timeout: 60000 });
    await page.waitForTimeout(4000);
    await shot(page, 'explore-notebook.png');
    log('  status-ish: ' + JSON.stringify(await dumpStatusCandidates(page), null, 1));
    // command palette discovery
    await page.keyboard.press('Control+Shift+C');
    await page.waitForTimeout(1200);
    const pal = await page.evaluate(() => {
        const els = [...document.querySelectorAll('[class*="CommandPalette"], [class*="command-palette"]')];
        return els.slice(0, 8).map((e) => ({ tag: e.tagName, cls: (e.className?.baseVal ?? e.className ?? '').toString().slice(0, 90) }));
    });
    log('  palette elements: ' + JSON.stringify(pal));
    await shot(page, 'explore-palette.png');
    await page.keyboard.press('Escape');
    // run a cell to see indicator behavior live
    await page.click('.jp-Cell .cm-content');
    await page.keyboard.type('print(1)');
    await page.keyboard.press('Shift+Enter');
    await page.waitForTimeout(6000);
    await shot(page, 'explore-after-run.png');
    log('  indicator after run: ' + (await indicatorState(page)));
    log('  status-ish (post-run): ' + JSON.stringify(await dumpStatusCandidates(page), null, 1));
}

// --- main ---------------------------------------------------------------------
async function main() {
    log(`== browser tests @ ${URL}  (artifacts: ${path.relative(process.cwd(), ART)})`);
    const browser = await launch();
    // ignoreHTTPSErrors: the harness must also run against TLS=1 instances,
    // whose self-signed cert a test browser would otherwise reject.
    const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, ignoreHTTPSErrors: true });
    // Logged in once, outside the page: the context keeps the cookie, and the token stays out of the page's URL and logs.
    if (TOKEN) {
        const r = await context.request.get(`${URL}/lab`, { headers: { Authorization: `token ${TOKEN}` } });
        assert(r.ok(), `the server refuses the token (HTTP ${r.status()})`);
    }
    const page = await context.newPage();
    attachCapture(page, 'main');

    const scratch = writeScratch(EXPLORE ? 'explore' : undefined);
    log(`scratch notebook: work/${scratch}`);

    if (EXPLORE) {
        await explore(page, scratch);
    } else {
        await scenario(page, 'S1 load-health', () => s1LoadHealth(page));
        await scenario(page, 'S2 cell-run', () => s2CellRun(page, scratch));
        await scenario(page, 'S3 kernel-restart', () => s3KernelRestart(page, scratch));
        await scenario(page, 'S4 output-persist', () => s4OutputPersist(page, scratch));
        await scenario(page, 'S5 restart-twice', () => s5RestartTwice(page, scratch));
    }

    fs.writeFileSync(path.join(ART, 'console.log'), consoleLog.join('\n') + '\n');
    log('');
    for (const r of results) log(`${r.ok ? 'PASS' : 'FAIL'}  ${r.name} (${(r.ms / 1000).toFixed(1)}s)${r.ok ? ' — ' + r.info : ' — ' + (r.error || '').split('\n')[0]}`);
    const failed = results.filter((r) => !r.ok).length;
    log(`console/pageerror capture: ${consoleLog.length} lines -> ${path.join(ART, 'console.log')}`);
    await browser.close();
    process.exit(failed ? 1 : 0);
}

main().catch((e) => { console.error('harness error:', e); process.exit(2); });
