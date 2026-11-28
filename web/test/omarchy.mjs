#!/usr/bin/env node
// SPDX-License-Identifier: MIT
// Copyright (C) 2026 Pooya Parsa <pooya@pi0.io>
// Omarchy's desktop in the page (headless Chromium, over DevTools): the
// page loaded on the Omarchy image (guest/distro/omarchy) with guest GL
// (Mesa's virgl on the browser's WebGL2; SwiftShader here), no network and
// no data disk. The image starts the desktop itself (kw-session.service:
// uwsm, Hyprland, Omarchy's shell). Every --every seconds the display's
// frame (the KMS scanout) is saved to OUT as a PNG; once the shell has its
// bar, Super+Return opens a terminal. PASS: Hyprland runs on virgl, the
// shell's bar is up, a terminal opened and a frame had many colours.
//
//   node web/test/omarchy.mjs [--dev] [--port 8093] [--out DIR] [--timeout S] [--every S]
//                             [--gl 0|1] [--cpus N] [--mem MiB] [--size WxH]
//
// --dev runs against the Vite dev server (a local build's kernel, images and
// GL renderer: vendor/build), else against web/.output. --gl 0: no 3D
// (Mesa's llvmpipe on the CPU, as the CLI's --gpu). The technique (frames
// read back through KW.vm.readFrame(), keys through KW.vm.evdev) follows
// albertjunkim/unkernel's test of its Arch image.
import { spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { findChrome, opt, sleep, startServer } from "./lib.mjs";

/** Headless Chromium with WebGL2 on SwiftShader (as test/gl/page-check.mjs), one page. */
async function openGlPage() {
	const profile = mkdtempSync(join(tmpdir(), "kw-omarchy-"));
	const dport = 30000 + Math.floor(Math.random() * 20000);
	const chrome = spawn(process.env.CHROME || findChrome(), [
		"--headless=new", "--no-sandbox", "--use-angle=swiftshader", "--enable-unsafe-swiftshader", "--hide-scrollbars",
		`--remote-debugging-port=${dport}`, `--user-data-dir=${profile}`, "about:blank",
	], { stdio: ["ignore", "ignore", "ignore"] });
	let target;
	for (let i = 0; i < 100 && !target; i++) {
		await sleep(100);
		try { target = (await (await fetch(`http://127.0.0.1:${dport}/json/list`)).json()).find((t) => t.type === "page"); } catch {}
	}
	if (!target) { chrome.kill("SIGKILL"); throw new Error("chrome did not start"); }
	const ws = new WebSocket(target.webSocketDebuggerUrl);
	await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; });
	let id = 0;
	const pending = new Map(), exceptions = [], consoleLines = [];
	ws.onmessage = (m) => {
		const msg = JSON.parse(m.data);
		if (msg.id && pending.has(msg.id)) { pending.get(msg.id)(msg); pending.delete(msg.id); }
		if (msg.method === "Runtime.consoleAPICalled") consoleLines.push(msg.params.args.map((a) => a.value ?? a.description).join(" "));
		if (msg.method === "Runtime.exceptionThrown") exceptions.push(msg.params.exceptionDetails.exception?.description ?? msg.params.exceptionDetails.text);
	};
	const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
	const evaluate = async (expression) => {
		const r = await send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true });
		if (r.result?.exceptionDetails) throw new Error(`evaluate failed: ${r.result.exceptionDetails.exception?.description ?? expression.slice(0, 80)}`);
		return r.result?.result?.value;
	};
	await send("Runtime.enable");
	await send("Page.enable");
	return {
		send, evaluate, exceptions, consoleLines,
		async close() { try { ws.close(); } catch {} chrome.kill("SIGKILL"); await sleep(500); rmSync(profile, { recursive: true, force: true }); },
	};
}

const port = Number(opt("port", "8093"));
const out = opt("out", join(tmpdir(), "omarchy-page"));
const timeout = Number(opt("timeout", "900")) * 1000;
const every = Number(opt("every", "45")) * 1000;
const gl = opt("gl", "1"), cpus = opt("cpus", "4"), mem = opt("mem", "3072");
const [w, h] = opt("size", "1440x900").split("x").map(Number);
mkdirSync(out, { recursive: true });
const t0 = Date.now();
const lines = [];
const note = (s) => {
	const l = `${((Date.now() - t0) / 1000).toFixed(0).padStart(5)} s  ${s}`;
	console.log(l);
	lines.push(l);
};

const server = await startServer({ port });
const page = await openGlPage();
let ok = false;
try {
	await page.send("Emulation.setDeviceMetricsOverride", { width: w, height: h, deviceScaleFactor: 1, mobile: false });
	await page.send("Page.navigate", { url: `http://127.0.0.1:${port}/?distro=omarchy&data=0&net=0&gl=${gl}&cpus=${cpus}&mem=${mem}` });
	for (let i = 0; i < 900 && !(await page.evaluate("typeof globalThis.KW?.ready === 'function' && !!globalThis.KW.config").catch(() => false)); i++) await sleep(200);
	await page.evaluate("KW.ready().then(() => 1)");
	note(`booted: ${await page.evaluate("JSON.stringify({ guest: KW.config.guest, gl: KW.config.gl, gpu: KW.config.gpu, glWhy: KW.config.glWhy, cpus: KW.config.cpus })")}`);
	const exec = (cmd, ms = 180000) => page.evaluate(`KW.vm.exec("bash", ["-c", ${JSON.stringify(cmd)}], { user: "root", timeout: ${ms} }).then((r) => r.stdout + r.stderr)`);
	note((await exec("cat /usr/lib/kw-image; ls /dev/dri | tr '\\n' ' '; systemctl is-system-running")).trim().replace(/\n/g, " | "));
	// As the session's user, in its Hyprland instance.
	const hypr = (cmd) => exec(`cd /run/user/1000/hypr 2>/dev/null && s=$(ls | head -1) && [ -n "$s" ] && su user -c 'XDG_RUNTIME_DIR=/run/user/1000 HYPRLAND_INSTANCE_SIGNATURE='$s' ${cmd}'`);
	let n = 0, up = false, bar = false, pressed = 0, term = false, colours = 0, last = 0, renderer = "";
	const shot = async (label) => {
		const r = await page.evaluate(`(async () => {
			const f = await KW.vm.readFrame();
			if (!f) return null;
			const c = new OffscreenCanvas(f.width, f.height);
			c.getContext("2d").putImageData(new ImageData(new Uint8ClampedArray(f.data), f.width, f.height), 0, 0);
			const seen = new Set();
			for (let i = 0; i < f.data.length; i += 4 * 97) seen.add((f.data[i] << 16) | (f.data[i + 1] << 8) | f.data[i + 2]);
			const b = new Uint8Array(await (await c.convertToBlob({ type: "image/png" })).arrayBuffer());
			let s = "";
			for (let i = 0; i < b.length; i += 32768) s += String.fromCharCode(...b.subarray(i, i + 32768));
			return { png: btoa(s), w: f.width, h: f.height, colours: seen.size, gl: KW.vm.gl ? JSON.stringify(KW.vm.gl.status) : "-" };
		})()`);
		if (!r) { note(`${label}: no frame`); return 0; }
		const name = `${String(++n).padStart(2, "0")}-${label}.png`;
		writeFileSync(`${out}/${name}`, Buffer.from(r.png, "base64"));
		note(`${name}: ${r.w}x${r.h}, ${r.colours} colours; gl ${r.gl}`);
		return r.colours;
	};
	while (Date.now() - t0 < timeout) {
		await sleep(10000);
		const ps = await exec("pgrep -x Hyprland >/dev/null && echo H; pgrep -x quickshell >/dev/null && echo Q; pgrep -x foot >/dev/null && echo F; systemctl is-active kw-session");
		if (!up && ps.includes("H")) { up = true; note("Hyprland is running"); }
		if (up && !ps.includes("H")) { note(`Hyprland exited (kw-session: ${ps.trim().split("\n").pop()})`); break; }
		if (up && !renderer) {
			renderer = ((await exec("grep -h -m1 -o -E 'Renderer: (virgl|llvmpipe|softpipe).*' /run/user/1000/hypr/*/hyprland.log 2>/dev/null")).trim());
			if (renderer) note(renderer);
		}
		if (up && !bar && /omarchy-bar/.test(await hypr("hyprctl layers"))) { bar = true; note("the shell's bar is up"); }
		if (bar && !term && Date.now() - pressed > 90000) {
			await page.evaluate("(() => { const e = KW.vm.evdev; e.key(125, true); e.key(28, true); e.key(28, false); e.key(125, false); return 1; })()");
			pressed = Date.now();
			note("pressed Super+Return");
		}
		if (!term && ps.includes("F")) { term = true; note("a terminal (foot) is running"); }
		if (Date.now() - last >= every) { last = Date.now(); colours = Math.max(colours, await shot("t")); }
		if (term && colours > 100 && Date.now() - pressed > 60000) break;
	}
	colours = Math.max(colours, await shot("end"));
	const wantRenderer = gl === "0" ? /llvmpipe/ : /virgl/;
	ok = up && bar && term && colours > 100 && wantRenderer.test(renderer);
	if (!wantRenderer.test(renderer)) note(`the renderer is not ${wantRenderer.source}`);
	writeFileSync(`${out}/logs.txt`, await exec(`echo "===== failed units"; systemctl --failed --no-pager --plain; echo "===== config errors"; ` +
		`for f in /run/user/1000/hypr/*/hyprland.log; do echo "===== $f"; tail -c 100000 "$f"; done; echo "===== journal"; journalctl -b --no-pager -o cat _UID=1000 | tail -n 300; echo "===== ps"; ps -eo pid,etime,time,rss,comm --sort=-time | head -30`));
	if (page.exceptions.length) writeFileSync(`${out}/exceptions.txt`, page.exceptions.join("\n"));
	writeFileSync(`${out}/console.txt`, page.consoleLines.join("\n"));
} catch (e) {
	note(`error: ${e.message}`);
} finally {
	note(ok ? "PASS" : "FAIL");
	writeFileSync(`${out}/summary.txt`, lines.join("\n") + "\n");
	await page.close();
	await server.kill();
	process.exit(ok ? 0 : 1);
}
