// Writes every app icon from yapcorn_icon.py. Needs Playwright.
//   node docs/icon/render.js [folder for the 512 px Google Play icon]
const { chromium } = require('playwright'), { execFileSync } = require('child_process');
const fs = require('fs'), os = require('os'), path = require('path');
const root = path.resolve(__dirname, '../..'), src = fs.mkdtempSync(path.join(os.tmpdir(), 'icon-'));
execFileSync('python3', ['-B', path.join(__dirname, 'yapcorn_icon.py'), src]);
const res = path.join(root, 'app/android/app/src/main/res'), ios = path.join(root, 'app/ios/Runner/Assets.xcassets/AppIcon.appiconset');
const read = (f) => fs.readFileSync(path.join(src, f), 'utf8');
(async () => {
  const browser = await chromium.launch();
  const shot = async (svg, size, out, css = '', alpha = false) => {
    const page = await browser.newPage({ viewport: { width: size, height: size } });
    const src64 = Buffer.from(svg).toString('base64');
    await page.setContent(`<body style="margin:0;background:transparent"><img style="display:block;width:${size}px;height:${size}px;${css}" src="data:image/svg+xml;base64,${src64}">`);
    await page.screenshot({ path: out, omitBackground: alpha });
    await page.close();
  };
  const icon = read('app-icon.svg'), dark = read('app-icon-dark.svg');
  for (const [name, size] of Object.entries({ mdpi: 48, hdpi: 72, xhdpi: 96, xxhdpi: 144, xxxhdpi: 192 })) {
    const dir = path.join(res, `mipmap-${name}`);
    await shot(icon, size, path.join(dir, 'ic_launcher.png'), 'border-radius:22%', true); // Android 7 only
    await shot(read('monochrome.svg'), size * 108 / 48, path.join(dir, 'ic_launcher_monochrome.png'), '', true);
  }
  for (const layer of ['foreground', 'background']) fs.copyFileSync(path.join(src, `ic_launcher_${layer}.xml`), path.join(res, `drawable/ic_launcher_${layer}.xml`));
  await shot(icon, 1024, path.join(ios, 'AppIcon.png'));
  await shot(dark, 1024, path.join(ios, 'AppIcon-dark.png'));
  await shot(dark, 1024, path.join(ios, 'AppIcon-tinted.png'), 'filter:grayscale(1)');
  await shot(icon, 192, path.join(root, 'app/assets/images/yapcorn-mark.png'));
  const hero = path.join(src, 'hero.svg'), heroPage = await browser.newPage({ viewport: { width: 1296, height: 800 } });
  fs.writeFileSync(hero, execFileSync('python3', ['-B', path.join(__dirname, 'hero.py')]));
  await heroPage.goto('file://' + hero);
  await heroPage.screenshot({ path: path.join(src, 'hero.png') });
  execFileSync('convert', [path.join(src, 'hero.png'), '-quality', '88', path.join(root, 'app/assets/images/friends-night.webp')]); // ImageMagick
  for (const f of ['app-icon.svg', 'friends.svg']) fs.copyFileSync(path.join(src, f), path.join(__dirname, f));
  if (process.argv[2]) await shot(icon, 512, path.join(process.argv[2], 'app-icon-512.png'));
  await browser.close();
})();
