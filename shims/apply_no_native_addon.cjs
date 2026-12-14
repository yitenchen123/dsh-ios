#!/usr/bin/env node
/**
 * apply_no_native_addon.cjs —— 0.3.0 起 dsh-app-boot 无条件 require 原生 addon
 * node-addon-require-builtin（只有 macOS/Linux/Windows 预编译 .node，iOS 无法加载）。
 *
 * iOS 侧一直用 --expose-internals 启动 dsh（见 payload/var/jb/usr/bin/dsh），
 * 该 flag 下 Node 允许直接 require("internal/...")。cordis-plugin-loader 与
 * dsh-hmr 本身就带 require(id) 回退，只有 dsh-app-boot 的 internalModules()
 * 没有 —— 这里补上同样的回退（原生 addon 可用时仍优先用 addon）。
 *
 * 用法: node apply_no_native_addon.cjs <node_modules 目录>
 */
'use strict';
const fs = require('node:fs');
const path = require('node:path');

const MARK = '__DSH_IOS_NO_NATIVE_ADDON__';
const target = path.join(process.argv[2] || '', '@deepseek-ai/dsh-app-boot/lib');
const files = [
  path.join(target, 'index.js'),
  path.join(target, 'worker/profile-resolution-bootstrap.js'),
];
const OLD = `function internalModules() {
\tconst addon = createRequire(import.meta.url)("node-addon-require-builtin");
\tconst esmModule = addon.requireBuiltin("internal/modules/esm/loader");
\tconst cjsModule = addon.requireBuiltin("internal/modules/cjs/loader");
\tconst cjsHelpers = addon.requireBuiltin("internal/modules/helpers");
\tconst esmUtils = addon.requireBuiltin("internal/modules/esm/utils");
\tconst esmResolve = addon.requireBuiltin("internal/modules/esm/resolve");`;
const NEW = `function internalModules() {
\t// ${MARK}: iOS 无原生 addon；--expose-internals 下直接 require 内部模块。
\tlet _addon; try { _addon = createRequire(import.meta.url)("node-addon-require-builtin"); } catch {}
\tconst _requireInternal = (id) => {
\t\tif (_addon) { try { return _addon.requireBuiltin(id); } catch {} }
\t\treturn createRequire(import.meta.url)(id);
\t};
\tconst esmModule = _requireInternal("internal/modules/esm/loader");
\tconst cjsModule = _requireInternal("internal/modules/cjs/loader");
\tconst cjsHelpers = _requireInternal("internal/modules/helpers");
\tconst esmUtils = _requireInternal("internal/modules/esm/utils");
\tconst esmResolve = _requireInternal("internal/modules/esm/resolve");`;

let patched = 0, skipped = 0, failed = 0;
for (const f of files) {
  if (!fs.existsSync(f)) { continue; }
  let s = fs.readFileSync(f, 'utf8');
  if (s.includes(MARK)) { skipped++; continue; }
  // 正则按行匹配，容忍缩进/换行差异
  const re = /function internalModules\(\) \{\s*\n\s*const addon = createRequire\(import\.meta\.url\)\("node-addon-require-builtin"\);\s*\n\s*const esmModule = addon\.requireBuiltin\("internal\/modules\/esm\/loader"\);\s*\n\s*const cjsModule = addon\.requireBuiltin\("internal\/modules\/cjs\/loader"\);\s*\n\s*const cjsHelpers = addon\.requireBuiltin\("internal\/modules\/helpers"\);\s*\n\s*const esmUtils = addon\.requireBuiltin\("internal\/modules\/esm\/utils"\);\s*\n\s*const esmResolve = addon\.requireBuiltin\("internal\/modules\/esm\/resolve"\);/;
  if (!re.test(s)) {
    console.error(`[FAIL] 锚点未命中: ${f}`);
    failed++; continue;
  }
  s = s.replace(re, NEW);
  fs.writeFileSync(f, s, 'utf8');
  console.log(`  [ OK ] ${path.relative(process.cwd(), f)} 原生 addon 回退已注入`);
  patched++;
}
console.log(`  no-native-addon: patched=${patched} already=${skipped} failed=${failed}`);
process.exit(failed || patched + skipped === 0 ? 1 : 0);
