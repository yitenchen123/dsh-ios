#!/usr/bin/env node
'use strict';

// iOS A11 / --jitless（nowasm）下，Worker 即使传了 execArgv: [] 也会重新启用 V8 JIT，
// 线程一执行 JIT 代码就被信号打死。rc.4 的 session-persistence-jsonl 在加载/校验会话时
// 会起 verification worker，因此一进工作台就 SIGSEGV/SIGBUS。
// 这里把 worker 的核心函数派生为普通模块，在主线程直接调用；sqlite compaction 同理。

const fs = require('fs');
const path = require('path');

const NM = process.argv[2];
if (!NM) {
    console.error('用法: apply_session_worker_main_thread_patch.cjs <node_modules>');
    process.exit(2);
}

const MARK = '__DSH_IOS_MAIN_THREAD_WORKER__';
function fail(msg) {
    console.error('[session-worker-patch] ' + msg);
    process.exit(1);
}

function deriveMainThreadModule(workerFile, exportName) {
    const src = fs.readFileSync(workerFile, 'utf8');
    if (src.includes(MARK)) return;
    const marker = '//#region lib/types/worker.js';
    const idx = src.lastIndexOf(marker);
    if (idx < 0) fail('未找到 worker 区域: ' + workerFile);
    const tail = src.slice(idx);
    if (!tail.includes('parentPort')) fail('worker 区域不含 parentPort 入口: ' + workerFile);
    const core = src.slice(0, idx);
    if (!core.includes('function ' + exportName + '(') && !core.includes('async function ' + exportName + '(')) {
        fail('worker 核心缺少 ' + exportName + ': ' + workerFile);
    }
    if (core.includes('parentPort')) fail('worker 核心仍依赖 parentPort: ' + workerFile);
    const derived = workerFile.replace(/worker\.cjs$/, 'worker-main-thread.cjs');
    fs.writeFileSync(derived,
        core.replace(/\s*$/, '\n') +
        `// ${MARK}\nmodule.exports = { ${exportName} };\n`);
    console.log('    派生主线程模块: ' + path.basename(derived) + ' -> ' + exportName);
}

function patchJsonl() {
    const dir = path.join(NM, '@deepseek-ai/dsh-session-persistence-jsonl/lib');
    const indexFile = path.join(dir, 'index.js');
    if (!fs.existsSync(indexFile)) {
        console.log('    跳过 session-persistence-jsonl（未安装）');
        return;
    }
    deriveMainThreadModule(path.join(dir, 'worker.cjs'), 'verifyJsonlCurrentGeneration');
    let src = fs.readFileSync(indexFile, 'utf8');
    if (src.includes(MARK)) return;
    const startMarker = 'function runVerificationWorker(path, compression, expectedId, expectedEventCount, expectedPrefix, signal) {';
    const endMarker = 'function verifierAbortError(signal) {';
    const start = src.indexOf(startMarker);
    const end = src.indexOf(endMarker, start);
    if (start < 0 || end < 0) fail('未找到 runVerificationWorker 锚点');
    const replacement = `function runVerificationWorker(path, compression, expectedId, expectedEventCount, expectedPrefix, signal) {
	// ${MARK}
	return (async () => {
		signal?.throwIfAborted();
		try {
			const mod = await import("./worker-main-thread.cjs");
			const verify = mod.verifyJsonlCurrentGeneration ?? mod.default?.verifyJsonlCurrentGeneration;
			if (typeof verify !== "function") throw new Error("migration verifier module did not export verifyJsonlCurrentGeneration");
			signal?.throwIfAborted();
			const result = await verify(path, compression, expectedId, expectedEventCount, expectedPrefix);
			signal?.throwIfAborted();
			return result;
		} catch (error) {
			if (signal?.aborted) throw verifierAbortError(signal);
			throw error;
		}
	})();
}
`;
    src = src.slice(0, start) + replacement + src.slice(end);
    fs.writeFileSync(indexFile, src);
    console.log('    session-persistence-jsonl 校验已改主线程');
}

function patchSqlite() {
    const dir = path.join(NM, '@deepseek-ai/dsh-session-persistence-sqlite/lib');
    const indexFile = path.join(dir, 'index.js');
    if (!fs.existsSync(indexFile)) {
        console.log('    跳过 session-persistence-sqlite（未安装）');
        return;
    }
    deriveMainThreadModule(path.join(dir, 'worker.cjs'), 'runCompaction');
    let src = fs.readFileSync(indexFile, 'utf8');
    if (src.includes(MARK)) return;
    const startMarker = 'async function vacuumStorage(path, sql) {';
    const endMarker = '//#endregion\n//#region lib/types/sqlite.js';
    const start = src.indexOf(startMarker);
    const end = src.indexOf(endMarker, start);
    if (start < 0 || end < 0) fail('未找到 vacuumStorage 锚点');
    const replacement = `async function vacuumStorage(path, sql) {
	// ${MARK}
	const request = {
		path,
		appId: APPLICATION_ID,
		version: 3,
		vacuum: sql.text("store/vacuum"),
		checkpoint: sql.text("store/checkpoint")
	};
	try {
		const mod = await import("./worker-main-thread.cjs");
		const runCompaction = mod.runCompaction ?? mod.default?.runCompaction;
		if (typeof runCompaction !== "function") throw new Error("SQLite compaction module did not export runCompaction");
		const reply = runCompaction(request);
		const result = response.safeParse(reply);
		if (!result.success) throw new Error("Compaction returned an invalid result");
		if (result.data.status === "done") {
			const { beforeBytes, afterBytes, checkpointPending } = result.data;
			return {
				beforeBytes,
				afterBytes,
				checkpointPending
			};
		}
		if (result.data.status === "locked") throw new HarnessError("Another SQLite connection prevents compaction; close it and retry", "SESSION_STORAGE_LOCKED");
		throw new HarnessError("SQLite compaction did not complete; check disk space and storage access", "SESSION_STORAGE_COMPACTION_FAILED", { cause: new Error(result.data.message) });
	} catch (error) {
		if (error instanceof HarnessError) throw error;
		throw new HarnessError("SQLite compaction did not complete; check disk space and storage access", "SESSION_STORAGE_COMPACTION_FAILED", { cause: error });
	}
}
`;
    src = src.slice(0, start) + replacement + src.slice(end);
    fs.writeFileSync(indexFile, src);
    console.log('    session-persistence-sqlite compaction 已改主线程');
}

patchJsonl();
patchSqlite();
