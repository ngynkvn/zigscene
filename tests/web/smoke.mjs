// Exercise the shipped WebAssembly bundle, including real canvas input.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { readFile, mkdir, writeFile } from 'node:fs/promises';
import { chromium } from 'playwright';

const bundle = new URL('../../zig-out/web/', import.meta.url);
const artifacts = new URL('../../.tmp/web-check/', import.meta.url);
await mkdir(artifacts, { recursive: true });
const server = createServer(async (request, response) => {
  const name = new URL(request.url, 'http://localhost').pathname.slice(1) || 'index.html';
  if (!['index.html', 'index.js', 'index.wasm'].includes(name)) {
    response.writeHead(404).end();
    return;
  }
  try {
    response.setHeader('Content-Type', name.endsWith('.wasm') ? 'application/wasm' : name.endsWith('.js') ? 'text/javascript' : 'text/html');
    response.end(await readFile(new URL(name, bundle)));
  } catch (error) {
    response.writeHead(500).end(String(error));
  }
});
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
let browser;
try {
  browser = await chromium.launch({
    executablePath: process.env.CHROMIUM_PATH || undefined,
    args: ['--autoplay-policy=no-user-gesture-required', '--enable-unsafe-swiftshader', '--mute-audio'],
  });
  for (const rejectShader of [false, true]) {
    const page = await browser.newPage({ viewport: { width: 1024, height: 768 } });
    const messages = [];
    const errors = [];
    page.on('console', message => messages.push(message.text()));
    page.on('pageerror', error => {
      if (!errors.includes(error.message)) {
        errors.push(error.message);
        console.error(error);
      }
    });
    await page.addInitScript(reject => {
      window.sceneDraws = 0;
      window.marblingDraws = 0;
      const marblingPrograms = new WeakSet();
      const activePrograms = new WeakMap();
      for (const context of [WebGLRenderingContext, WebGL2RenderingContext]) {
        for (const name of ['drawArrays', 'drawElements']) {
          const original = context.prototype[name];
          context.prototype[name] = function (...args) {
            window.sceneDraws++;
            if (marblingPrograms.has(activePrograms.get(this))) window.marblingDraws++;
            return original.apply(this, args);
          };
        }
        const select = context.prototype.useProgram;
        context.prototype.useProgram = function (program) {
          activePrograms.set(this, program);
          return select.call(this, program);
        };
        const locate = context.prototype.getUniformLocation;
        context.prototype.getUniformLocation = function (program, name) {
          const location = locate.call(this, program, name);
          if (location && name === 'surfaceFinish') marblingPrograms.add(program);
          return location;
        };
        const source = context.prototype.shaderSource;
        context.prototype.shaderSource = function (shader, code) {
          const postEffect = code.includes('chromaFactor') || code.includes('surfaceFinish');
          return source.call(this, shader, reject && postEffect ? 'invalid shader' : code);
        };
      }
    }, rejectShader);
    await page.goto(`http://127.0.0.1:${server.address().port}`);
    const canvas = page.locator('canvas');
    const advance = async () => {
      const previous = await page.evaluate(() => window.sceneDraws);
      try {
        await page.waitForFunction(start => window.sceneDraws > start + 100, previous, { timeout: 15000 });
      } catch (error) {
        await writeFile(new URL(`console-${rejectShader}.log`, artifacts), messages.join('\n'));
        console.error(messages.slice(-20).join('\n'));
        throw error;
      }
      assert.deepEqual(errors, [], 'the application must keep rendering without traps');
    };
    const click = async (x, y) => {
      await canvas.click({ position: { x, y }, delay: 100 });
      await advance();
    };
    // Generated fixture used only by the browser test; no bundled demo audio.
    const wav = Buffer.alloc(44 + 44100 * 2 * 2);
    wav.write('RIFF'); wav.writeUInt32LE(wav.length - 8, 4); wav.write('WAVEfmt ', 8);
    wav.writeUInt32LE(16, 16); wav.writeUInt16LE(1, 20); wav.writeUInt16LE(1, 22);
    wav.writeUInt32LE(44100, 24); wav.writeUInt32LE(88200, 28);
    wav.writeUInt16LE(2, 32); wav.writeUInt16LE(16, 34); wav.write('data', 36);
    wav.writeUInt32LE(wav.length - 44, 40);
    for (let i = 0; i < 88200; i++) wav.writeInt16LE(Math.round(2000 * Math.sin(i * Math.PI * 2 * 440 / 44100)), 44 + i * 2);
    await advance();
    await canvas.screenshot({ path: new URL(`welcome-${rejectShader}.png`, artifacts).pathname });
    if (!rejectShader) {
      let chooserOpened = false;
      const recordChooser = () => { chooserOpened = true; };
      page.on('filechooser', recordChooser);
      await click(337, 253); // Close the welcome dialog inside the split preview pane.
      await click(184, 342); // The welcome dialog's Open audio button is gone.
      page.off('filechooser', recordChooser);
      assert.equal(chooserOpened, false, 'the welcome dialog stays closed without audio');
    }
    const initialChooser = page.waitForEvent('filechooser', { timeout: 15000 });
    const openAudio = rejectShader ? { x: 184, y: 342 } : { x: 665, y: 670 };
    await canvas.click({ position: openAudio, delay: 100 });
    await (await initialChooser).setFiles({ name: 'initial.wav', mimeType: 'audio/wav', buffer: wav });
    await advance();
    assert.ok(messages.some(message => message.includes('initial.wav') && message.includes('successfully')), messages.join('\n'));
    await page.keyboard.press('Space'); // Pause/resume must leave rendering alive.
    await advance();
    await page.keyboard.press('Space');
    await advance();
    // Exercise click-to-drag panning in the default split Network workspace.
    await page.mouse.move(700, 460);
    await page.mouse.down();
    await page.mouse.move(620, 410, { steps: 6 });
    await page.mouse.up();
    await advance();
    await canvas.screenshot({ path: new URL(`network-${rejectShader}.png`, artifacts).pathname });
    // Save, replace and duplicate a preset: the old whole-library rollback
    // exhausted the web stack here even though compilation succeeded.
    await click(375, 20); // Looks.
    await page.keyboard.down("PageDown");
    await advance();
    await page.keyboard.up("PageDown");
    await advance();
    await canvas.screenshot({ path: new URL(`presets-before-${rejectShader}.png`, artifacts).pathname });
    await click(58, 458); // Save as.
    await click(160, 458); // Replace.
    await click(262, 458); // Duplicate.
    await canvas.screenshot({ path: new URL(`presets-after-${rejectShader}.png`, artifacts).pathname });
    await click(120, 606); // Load the saved look.
    assert.equal(await page.evaluate(() => window.marblingDraws), 0, 'marbling starts hidden');
    await click(281, 20); // Layers.
    await click(25, 279); // Marbling visibility in the layer stack.
    assert.equal(await page.evaluate(() => window.marblingDraws > 0), !rejectShader, 'enabled marbling draws when its shader is available');
    await click(286, 279); // Solo Marbling.
    await page.mouse.move(850, 385);
    await advance();
    await canvas.screenshot({ path: new URL(`marbling-${rejectShader}.png`, artifacts).pathname });
    await click(563, 20); // Settings.
    await click(160, 199); // Change the FPS limit before resetting it.
    await click(165, 98); // Reset all settings.
    await canvas.screenshot({ path: new URL(`reset-${rejectShader}.png`, artifacts).pathname });
    const marblingAfterReset = await page.evaluate(() => window.marblingDraws);
    await advance();
    assert.equal(await page.evaluate(() => window.marblingDraws), marblingAfterReset, 'reset hides marbling');
    await click(179, 20); // Toggle Network off to exercise full-canvas scene view.
    await click(179, 20); // Toggle Network back on.
    // A real dropped PCM file also drives the analysis stack on the main loop.
    const chooser = page.waitForEvent('filechooser', { timeout: 15000 });
    await canvas.click({ position: { x: 665, y: 670 }, delay: 100 });
    await (await chooser).setFiles({ name: 'chosen.wav', mimeType: 'audio/wav', buffer: wav });
    await advance();
    assert.ok(messages.some(message => message.includes('chosen.wav') && message.includes('successfully')), messages.join('\n'));
    await canvas.evaluate((element, encoded) => {
      const data = Uint8Array.from(atob(encoded), c => c.charCodeAt(0));
      const transfer = new DataTransfer();
      const file = new File([data], 'smoke.wav', { type: 'audio/wav' });
      transfer.items.add(file);
      // Supply the directory-entry wrapper absent from synthetic file drops.
      const original = DataTransferItem.prototype.webkitGetAsEntry;
      DataTransferItem.prototype.webkitGetAsEntry = function () {
        const dropped = this.getAsFile();
        return { fullPath: `/${dropped.name}`, isFile: true, file: done => done(dropped) };
      };
      try {
        element.dispatchEvent(new DragEvent('drop', { bubbles: true, cancelable: true, dataTransfer: transfer }));
      } finally {
        DataTransferItem.prototype.webkitGetAsEntry = original;
      }
    }, wav.toString('base64'));
    await advance();
    assert.ok(messages.some(message => message.includes('smoke.wav') && message.includes('successfully')), messages.join('\n'));
    await canvas.screenshot({ path: new URL(`audio-${rejectShader}.png`, artifacts).pathname });
    const fallback = messages.some(message => message.includes('post-processing shader unavailable'));
    assert.equal(fallback, rejectShader, 'the post shader should work, with a graceful fallback only when rejected');
    assert.equal(messages.some(message => message.includes('marbling shader unavailable')), rejectShader);
    if (!rejectShader) assert.ok(!messages.some(message => /SHADER:.*(failed|error)/i.test(message)), messages.join('\n'));
    await writeFile(new URL(`console-${rejectShader}.log`, artifacts), messages.join('\n'));
    await page.close();
    console.log(`Web startup, presets, marbling, reset, welcome/player file choosers and dropped audio passed (shader fallback: ${rejectShader}).`);
  }
} finally {
  await browser?.close();
  await new Promise(resolve => server.close(resolve));
}
