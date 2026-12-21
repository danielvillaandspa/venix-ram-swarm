// Run with Node and Playwright. Set CHROMIUM_PATH to use a local Chromium binary.
'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require('playwright');

const dashboard = path.join(__dirname, '..', 'dashboard.html');
const html = fs.readFileSync(dashboard, 'utf8');
const marker = '__VENIX_DATA__';
const client = {
  pid: 846913, parent: null, session: 378, kind: 'game', name: 'RobloxPlayerBeta.exe',
  started: '2026-01-01T00:00:00.0000000Z', privateMiB: 20, workingMiB: 85, commitMiB: 160, cpu: 4
};
const point = (processes, seconds = 0, warnings = []) => ({
  time: new Date(Date.UTC(2026, 0, 1, 0, 1, seconds)).toISOString(),
  session: 378, totalMiB: 8192, availableMiB: 768, cpu: 40, processes, warnings
});
const capture = (...a) => ({ mode: 'capture', a, b: [] });
const cell = (page, row, col) => page.locator('#list tr').nth(row).locator('td').nth(col).innerText();

async function exportRows(page, filename) {
  const [file] = await Promise.all([page.waitForEvent('download'), page.click('#export')]);
  try {
    assert.equal(file.suggestedFilename(), filename);
    const chunks = [];
    for await (const chunk of await file.createReadStream()) chunks.push(chunk);
    const text = Buffer.concat(chunks).toString('utf8');
    const [header, ...rows] = text.trimEnd().split(/\r?\n/);
    assert.equal(header, 'mode,phase,session_alias,row_alias,role,private_MiB,working_MiB,commit_MiB,cpu_percent');
    return rows.map(line => line.split(','));
  } finally {
    await file.delete();
  }
}

async function checkMobile(page) {
  for (const width of [320, 390]) {
    await page.setViewportSize({ width, height: 800 });
    const sizes = await page.evaluate(() => ({
      pageWidth: document.documentElement.scrollWidth,
      overflow: [...document.querySelectorAll('.tools, .seg, .stats, .panel, .wrap')]
        .filter(el => el.scrollWidth > el.clientWidth + 1).map(el => el.className),
      tableScroll: getComputedStyle(document.querySelector('#region')).overflowX
    }));
    assert.equal(sizes.pageWidth, width, 'Only the process table may scroll sideways');
    assert.deepEqual(sizes.overflow, []);
    assert.equal(sizes.tableScroll, 'auto');
  }
  await page.setViewportSize({ width: 1280, height: 800 });
}

async function run() {
  assert.equal(html.split(marker).length, 2, 'The capture must have one injection point');
  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH || undefined });
  try {
    const context = await browser.newContext({ offline: true, locale: 'en-US', acceptDownloads: true });
    context.setDefaultTimeout(6000);
    const external = [], errors = [];
    context.on('request', request => {
      if (!/^(file|blob|data|about):/.test(request.url())) external.push(request.url());
    });
    context.on('page', p => {
      p.on('pageerror', e => errors.push(e.message));
      p.on('websocket', socket => external.push(socket.url()));
    });
    const page = await context.newPage();
    await page.addInitScript(() => {
      window.printCount = 0;
      window.print = () => { window.printCount++; };
    });
    await page.goto(pathToFileURL(dashboard).href);
    const count = selector => page.locator(selector).count();
    const label = selector => page.locator(selector).innerText();
    assert.equal(await label('#flag'), 'Demo data');
    assert.equal(await page.getAttribute('html', 'lang'), 'en');
    assert.equal(await page.getAttribute('#b', 'aria-pressed'), 'true');
    assert.equal(await count('#ranks button'), 4);
    assert.equal(await count('#list tr'), 16);
    assert.equal(await count('#plot path'), 2);
    assert.equal(await count('#plot circle'), 26);
    assert.equal(await label('#amount .delta'), '−324.0 MiB');
    const fullAmount = await label('#amount .big');
    await checkMobile(page);
    await page.click('#a');
    assert.equal(await page.getAttribute('#a', 'aria-pressed'), 'true');
    assert.equal(await count('#headers th'), 7);
    assert.equal(await count('#plot path'), 1);
    assert.equal(await count('#amount .delta'), 0);
    assert.notEqual(await label('#amount .big'), fullAmount);
    await page.click('#b');
    assert.equal(await count('#headers th'), 8);

    await page.click('#ranks [data-session="2"]');
    assert.equal(await page.inputValue('#session'), '2');
    assert.equal(await count('#list tr'), 4);
    await page.selectOption('#kind', 'manager');
    assert.equal(await count('#list tr'), 1);
    assert.equal(await cell(page, 0, 1), '2');
    assert.equal(await label('#amount .big'), fullAmount, 'Filters are restricted to the table and CSV');
    const manager = await exportRows(page, 'venix-demo-B.csv');
    assert.equal(manager.length, 1);
    assert.deepEqual(manager[0].slice(0, 5), ['demo', 'B', 'S1', 'P1', 'manager']);
    await page.click('#lang');
    assert.equal(await page.getAttribute('html', 'dir'), 'rtl');
    assert.equal(await page.getAttribute('html', 'lang'), 'ar');
    assert.match(await label('#title'), /الذاكرة/);
    assert.match(await label('#flag'), /تجريبية/);
    assert.equal(await page.inputValue('#kind'), 'manager');
    await checkMobile(page);
    await page.click('#reset');
    assert.equal(await count('#list tr'), 16);
    await page.selectOption('#sort', 'pid');
    const ids = (await page.locator('#list td:nth-child(3)').allInnerTexts()).map(Number);
    assert.deepEqual(ids, ids.slice().sort((x, y) => x - y));
    await page.click('#a');
    const exported = await exportRows(page, 'venix-demo-A.csv');
    assert.equal(exported.length, 16);
    exported.forEach((row, i) => {
      assert.equal(row.length, 9);
      assert.deepEqual(row.slice(0, 4), ['demo', 'A', 'S' + (1 + Math.floor(i / 4)), 'P' + (i + 1)]);
    });
    await page.click('#lang');
    assert.equal(await page.getAttribute('html', 'dir'), 'ltr');
    await page.click('#print');
    assert.equal(await page.evaluate(() => window.printCount), 1);
    await page.emulateMedia({ media: 'print' });
    assert.equal(await page.isVisible('#export'), false);
    assert.equal(await page.isVisible('#list'), true);
    const pdf = await page.pdf({ format: 'A4' });
    assert.equal(pdf.toString('ascii', 0, 5), '%PDF-');
    await page.close();

    // Each embedded payload gets a fresh JS realm. No fixture files are written.
    async function fixture(payload, check) {
      const tab = await context.newPage();
      const data = Buffer.from(JSON.stringify(payload), 'utf8').toString('base64');
      try {
        await tab.setContent(html.replace(marker, data));
        assert.equal(await tab.innerText('#flag'), 'Saved report');
        await check(tab);
      } finally {
        await tab.close();
      }
    }

    await fixture(capture(point([])), async p => {
      assert.equal(await p.isVisible('#groups'), false);
      assert.equal(await p.isDisabled('#export'), true);
      assert.equal(await p.innerText('#amount .big'), '—');
      assert.match(await p.innerText('#plot'), /No complete RAM/);
      assert.match(await p.innerText('#list'), /No matching/);
    });

    const hostile = '=1+1</script><img id="injected" src="x" onerror="window.unsafe=1"> العربية';
    const partial = { ...client, session: null, started: null, name: hostile, privateMiB: null, cpu: null };
    await fixture(capture(point([partial], 2, [hostile])), async p => {
      assert.equal(await p.innerText('#amount .big'), '—');
      assert.equal(await cell(p, 0, 3), '—');
      assert.equal(await cell(p, 0, 4), '85.0 MiB');
      assert.equal(await cell(p, 0, 6), '—');
      assert.equal(await p.textContent('#list .name bdi'), hostile);
      assert.ok((await p.textContent('#warn')).includes(hostile));
      assert.equal(await p.locator('#injected').count(), 0);
      assert.equal(await p.evaluate(() => window.unsafe), undefined);
      const rows = await exportRows(p, 'venix-capture-A.csv');
      assert.deepEqual(rows, [['capture', 'A', 'unknown', 'P1', 'game', '', '85.00', '160.00', '']]);
    });

    const cpuWarning = 'System CPU counter unavailable.';
    await fixture({ mode: 'compare', a: [point([client])],
      b: [point([{ ...client, privateMiB: 17 }], 2, [cpuWarning])] }, async p => {
        assert.equal(await p.innerText('#amount .delta'), '−3.0 MiB');
        assert.ok((await p.textContent('#warn')).includes(cpuWarning));
    });

    const restart = { ...client, started: '2026-01-01T00:01:01Z', privateMiB: 2 };
    for (const replacement of [restart, { ...client, pid: client.pid + 1 }, { ...client, privateMiB: null }]) {
      await fixture({ mode: 'compare', a: [point([client])], b: [point([replacement], 5)] }, async p => {
        assert.match(await p.innerText('#warn'), /deltas are withheld/);
        assert.equal(await p.locator('.delta').count(), 0);
        assert.equal(await cell(p, 0, 7), '—');
      });
    }

    const zero = { ...client, privateMiB: 0 };
    await fixture({ mode: 'compare', a: [point([client]), point([zero], 1)], b: [point([zero], 3)] }, async p => {
      assert.equal(await p.innerText('#amount .big'), '0.0');
      assert.equal(await p.innerText('#amount .delta'), '−10.0 MiB');
      assert.equal(await cell(p, 0, 7), '−10.0 MiB');
      assert.equal(await p.isVisible('#warn'), false);
    });

    assert.deepEqual(external, [], 'Offline reports must never contact a server');
    assert.deepEqual(errors, [], 'Unexpected browser exceptions');
    await context.close();
    console.log('Dashboard passed: offline demo, RTL, mobile, filters, print, alias CSV and seven embedded captures.');
  } finally {
    await browser.close();
  }
}

run().catch(error => { console.error(error); process.exitCode = 1; });
