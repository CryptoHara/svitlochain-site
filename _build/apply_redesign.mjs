// Post-processes already-built static HTML for the 2026-12 redesign (brand
// palette C3 "Corona", see assets/platform.css). Like add_seo_tags.mjs it
// patches the output files directly, because the pages come from several
// generators (template.mjs, gen_static_pages.mjs, hand-edited pages) and
// template.mjs is no longer in sync with the published HTML.
// Idempotent: every step checks whether it has already been applied.
// Run after any build:  node _build/apply_redesign.mjs
import { readFileSync, writeFileSync, readdirSync, statSync } from 'fs';
import { join, relative } from 'path';

const ROOT = new URL('../', import.meta.url).pathname;
const BASE = 'https://www.svitlochain.com';
const ASSET_VER = 'corona1';
const SKIP_DIRS =new Set(['.git', 'app', '_build', 'assets', 'node-client']);

function htmlFiles(dir) {
  const out = [];
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) {
      if (!SKIP_DIRS.has(name)) out.push(...htmlFiles(p));
    } else if (name.endsWith('.html')) out.push(p);
  }
  return out;
}

const attr = (s) => s.replace(/&/g, '&amp;').replace(/"/g, '&quot;');

function patch(html, file) {
  const rel = relative(ROOT, file);
  // JS-redirect stubs (no stylesheet) are left alone.
  if (!html.includes('/assets/platform.css') && !html.includes('/assets/style.css')) return html;

  // 1. <head>: favicon, theme-color, Open Graph / Twitter card.
  if (!html.includes('rel="icon"')) {
    html = html.replace('</head>', '<link rel="icon" type="image/png" href="/assets/images/logo-mark.png">\n<meta name="theme-color" content="#0D0B08">\n</head>');
  }
  if (!html.includes('property="og:title"')) {
    const title = (html.match(/<title>([^<]*)<\/title>/) || [])[1] || 'Svitlo Chain';
    const desc = (html.match(/<meta name="description" content="([^"]*)"/) || [])[1] || '';
    const url = (html.match(/<link rel="canonical" href="([^"]*)"/) || [])[1] || BASE + '/';
    const lang = (html.match(/<html lang="([^"]*)"/) || [])[1] || 'en';
    const og = [
      `<meta property="og:type" content="website">`,
      `<meta property="og:site_name" content="Svitlo Chain">`,
      `<meta property="og:title" content="${attr(title)}">`,
      desc && `<meta property="og:description" content="${desc}">`,
      `<meta property="og:url" content="${url}">`,
      `<meta property="og:image" content="${BASE}/assets/images/hero-cosmic-bg.jpg">`,
      `<meta property="og:locale" content="${lang}">`,
      `<meta name="twitter:card" content="summary_large_image">`,
    ].filter(Boolean).join('\n');
    html = html.replace('</head>', og + '\n</head>');
  }

  if (html.includes('class="site-nav')) {
    // 2. Logo: transparent mark instead of the 1024px JPEG; text label follows, so alt="".
    html = html.replace(
      /<img class="logo" src="\/assets\/images\/logo\.jpg" alt="[^"]*">/g,
      '<img class="logo" src="/assets/images/logo-mark.png" alt="" width="34" height="34">');

    // 3. Landmarks: skip link + <main> between the nav and the footer.
    if (!html.includes('class="skip-link"')) {
      html = html.replace(/<body([^>]*)>/, '<body$1>\n<a class="skip-link" href="#main">Skip to content</a>');
    }
    if (!/<main[\s>]/.test(html) && html.includes('<footer class="site-footer"')) {
      html = html.replace(/(<\/nav>\n)/, '$1<main id="main">\n');
      html = html.replace('<footer class="site-footer"', '</main>\n<footer class="site-footer"');
    } else if (/<main[\s>]/.test(html) && !/<main[^>]*id="main"/.test(html)) {
      html = html.replace(/<main(?![^>]*\bid=)/, '<main id="main"');
    }
  }

  // 4. Home hero: canvas scene (assets/site.js) replaces the drifting glass spheres.
  html = html.replace(/\n?\s*<div class="hero-spheres" aria-hidden="true">[\s\S]*?<\/div>/, '');

  // 5. Hero + closing CTA: the two buttons lead to two different funnels
  //    (providers -> platform page, developers -> developer section).
  const lang = (rel.match(/^([a-z]{2})\/index\.html$/) || [])[1];
  if (lang) {
    html = html.replace(
      new RegExp(`(<a href=")/${lang}/platform/(" class="btn btn-glass glass-sm">)`, 'g'),
      `$1/${lang}/#developers$2`);
  }

  // 6. Miner-mode feature card: inline white-on-brand styles -> .card-feature
  //    (white text on the new saffron would fail contrast).
  html = html
    .replace(/<div class="card" style="background:var\(--brown\);color:#fff;border:none">/g, '<div class="card card-feature">')
    .replace(/<h3 style="color:#fff">/g, '<h3>')
    .replace(/<div style="color:rgba\(255,255,255,\.88\);margin-top:8px">/g, '<div style="margin-top:8px">')
    .replace(/ style="margin-top:14px;background:rgba\(255,255,255,\.14\);color:#fff;border:1px solid rgba\(255,255,255,\.3\)"/g, ' style="margin-top:14px"');

  // 7. Cache-bust the restyled stylesheets (Cloudflare caches CSS for 4h and
  //    the file names are not hashed). Bump ASSET_VER on the next restyle.
  for (const css of ['platform.css', 'style.css', 'auth-modal.css']) {
    html = html.replaceAll(`href="/assets/${css}"`, `href="/assets/${css}?v=${ASSET_VER}"`);
  }

  // 8. Shared behaviour script.
  if (!html.includes('/assets/site.js')) {
    html = html.replace('</body>', `<script src="/assets/site.js?v=${ASSET_VER}" defer></script>\n</body>`);
  }
  return html;
}

let changed = 0;
for (const f of htmlFiles(ROOT)) {
  const before = readFileSync(f, 'utf8');
  const after = patch(before, f);
  if (after !== before) { writeFileSync(f, after); changed++; console.log('patched', relative(ROOT, f)); }
}
console.log(`${changed} file(s) changed`);
