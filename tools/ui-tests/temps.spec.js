const { test, expect } = require('@playwright/test');

// PhoneBox Seguro: one tile with the processor's and the graphics card's temperatures
test('the temperature tile shows the CPU and the GPU side by side, and a dash for the one that is missing', async ({ page }) => {
  await page.goto('/panel/style.css');
  await page.evaluate(() => {
    localStorage.clear();
    localStorage.setItem('pb-demo-config', JSON.stringify({ night: { enabled: false }, display: { language: 'es' }, shortcuts: [],
      pages: [{ id: 'test', title: 'Test', enabled: true, widgets: [{ id: 't', type: 'stat', x: 0, y: 5, w: 3, h: 1, options: { metric: 'temps' } }] }] }));
  });
  await page.goto('/panel/');
  const tile = page.locator('.w-stat');
  await expect(tile.locator('.t-label')).toHaveText('TEMPERATURA');
  await expect(tile.locator('.t-sub')).toHaveText(['CPU', 'GPU']);
  const show = (cpuTemp, temp) => page.evaluate(async ([cpuTemp, temp]) => {
    const { D, emit } = await import('/panel/main.js');
    window.onAppPause(true); // stop the demo's own samples
    D.state = { ...D.state, pc: { ...D.state.pc, cpuTemp, gpu: temp == null ? null : { ...D.state.pc.gpu, temp }, gpus: null } };
    emit('state');
  }, [cpuTemp, temp]);
  await show(71.4, 69);
  await expect(tile.locator('.t-val')).toHaveText(['71°C', '69°C']);
  const fits = await tile.evaluate((e) => [...e.querySelectorAll('.t-pair > div')].every((d) => d.getBoundingClientRect().right <= e.getBoundingClientRect().right));
  expect(fits).toBe(true);
  await show(71.4, null);
  await expect(tile.locator('.t-val')).toHaveText(['71°C', '—°C']);
});
