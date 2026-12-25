#!/usr/bin/env node
/*
 * Test of what the pages show about a high availability pair, and of the
 * guard against undoing an edit that came in while a page was open.
 *
 * The target is a single router, so the test answers the call for the
 * state of the pair itself; test/run-pair-tests.sh has two real nodes. The
 * test rewrites /etc/kea/kea-dhcp4.conf while it runs and puts the original
 * back.
 */
"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const {
	openPage, screenshot, waitForModal, main, footerButton, expectNotification,
	readRawConfig, writeRawConfig, interceptServiceCalls, fieldInput
} = require("./lib.js");

const FIXTURE = fs.readFileSync(path.join(__dirname, "..", "fixtures", "kea-dhcp4-rich.conf"), "utf8");
const NOW = 1900000000;

let step = 0;

function ok(message) {
	console.log("ok " + (++step) + " - " + message);
}

function pair(fields) {
	return { pair: {
		pair: true, enabled: true, me: "one", service: true, transport: "ok", file: "ok", now: NOW, level: "ok",
		nodes: [ { name: "one", label: "node1", me: true }, { name: "two", label: "<b>node2</b>", me: false } ],
		items: { dhcp4: { version: "1-a", time: NOW - 60, author: "two" } },
		problems: [], lost: [], ...fields
	} };
}

const refused = pair({ level: "bad", problems: [
	{ node: "two", item: "dhcp4", code: "invalid", detail: "cannot load <i>hook</i>", level: "bad" }
] });

main(async (page) => {
	const state = { blocked: [], replies: { getPairDetails: pair({ pair: false }) }, actions: { setPair: { result: true } } };
	const original = await readRawConfig(page, "dhcp4");
	const asked = [];

	await interceptServiceCalls(page, state);
	page.on("request", (request) => {
		const match = /"setPair",\{"action":"(\w+)"/.exec(request.postData() || "");

		if (match)
			asked.push(match[1]);
	});

	const box = (kind) => page.locator("#view .kea-pair-" + kind);

	try {
		await openPage(page, "overview", "Kea DHCP");
		await page.locator("#view .kea-overview-leases").waitFor();
		assert.equal(await page.locator("#view .kea-pair").count(), 0);
		ok("a router without a partner shows nothing about a pair");

		/* ---- making the nodes a pair ---- */

		state.replies.getPairDetails = pair({ enabled: false });
		await openPage(page, "overview", "Kea DHCP");
		await box("apart").waitFor();
		assert.match(await box("apart").textContent(), /This server and <b>node2<\/b> stand in for each other/);
		await screenshot(page, "pair-apart");
		await page.locator("#view .kea-pair-start").click();
		await waitForModal(page);
		assert.match(await page.locator(".modal").textContent(), /<b>node2<\/b> checks it, keeps a backup of its own files/);
		assert.deepEqual(asked, []);
		const useIt = async () => {
			await page.locator(".modal button", { hasText: /^Use it for both$/ }).click();
			await page.waitForFunction(() => !document.querySelector("#modal_overlay.active, body.modal-overlay-active"));
		};

		/* The backend looks at the files first, and may not take the request. */
		state.actions.setPair = { result: false, code: "include", item: "dhcp4", node: "one", detail: "", error: "x" };
		await useIt();
		await expectNotification(page, "The file of kea-dhcp4 on node1 includes other files");
		assert.deepEqual(asked, [ "start" ]);
		ok("a node whose file cannot be shared is not made the source, and the page says why");

		asked.length = 0;
		state.actions.setPair = { result: true };
		await page.locator("#view .kea-pair-start").click();
		await waitForModal(page);
		await useIt();
		await page.locator("#view .kea-pair-start[disabled]").waitFor();

		/* The next look finds the pair at work. */
		state.replies.getPairDetails = pair({ level: "wait", problems: [
			{ node: "two", item: "dhcp4", code: "silent", detail: "", level: "wait" } ] });
		await box("wait").waitFor({ timeout: 15000 });
		assert.deepEqual(asked, [ "start" ]);
		ok("the user makes this node's configuration that of the pair, after a question");

		/* ---- the other states ---- */

		state.replies.getPairDetails = refused;
		await box("bad").waitFor({ timeout: 15000 });
		assert.match(await box("bad").textContent(), /The pair is not identical.*<b>node2<\/b> refused.*cannot load <i>hook<\/i>/);
		assert.equal(await box("bad").locator("b, i").count(), 0);
		await screenshot(page, "pair-refused");
		await page.locator("#view .kea-pair-retry").click();
		await page.waitForFunction(() => true);
		await page.waitForTimeout(500);
		assert.deepEqual(asked, [ "start", "retry" ]);
		ok("a refusal is shown with its reason as text, and can be tried again");

		state.replies.getPairDetails = pair({ lost: [
			{ node: "one", item: "dhcp4", time: NOW - 90, by: "two", backup: "20260101T000000Z", at: NOW - 60 } ] });
		await box("ok").waitFor({ timeout: 15000 });
		assert.match(await box("ok").textContent(), /The last reported configurations match/);
		assert.match(await box("replaced").textContent(), /backup 20260101T000000Z on node1/);
		await screenshot(page, "pair-identical");
		await page.locator("#view .kea-pair-seen").click();
		await page.waitForTimeout(500);
		assert.deepEqual(asked, [ "start", "retry", "seen" ]);
		ok("an identical pair says so, and names a change that was replaced");

		state.replies.getPairDetails = pair();
		await openPage(page, "overview", "Kea DHCP");
		await page.locator("#view .kea-pair-stop").click();
		await waitForModal(page);
		await page.locator(".modal button", { hasText: /^End the pair$/ }).click();
		await page.waitForTimeout(500);
		assert.deepEqual(asked, [ "start", "retry", "seen", "stop" ]);
		ok("a pair can be ended, after a question");

		state.replies.getPairDetails = refused;
		await openPage(page, "services", "Kea Services");
		await box("bad").waitFor();
		assert.equal(await page.locator("#view .kea-pair-stop").count(), 0);
		ok("the Services page warns as well, and ending the pair is offered on the Overview page only");

		/* As LuCI has it for a user with read access only */
		state.replies.getPairDetails = pair();
		await openPage(page, "overview", "Kea DHCP");
		await box("ok").waitFor();
		assert.equal(await page.locator("#view .kea-pair-stop").count(), 1);
		await page.evaluate(() => {
			globalThis.L.env.nodespec.readonly = true;
		});
		state.replies.getPairDetails = pair({ level: "bad", problems: refused.pair.problems, lost: [
			{ node: "one", item: "dhcp4", time: NOW - 90, by: "two", backup: "", at: NOW - 60 } ] });
		await box("bad").waitFor({ timeout: 15000 });
		await box("replaced").waitFor();
		assert.equal(await page.locator("#view .kea-pair button, #view .kea-pair-replaced button").count(), 0);
		ok("a user who may only read sees the state and no buttons");

		/* ---- the pages that change a configuration ---- */

		await writeRawConfig(page, "dhcp4", FIXTURE);
		state.replies.getPairDetails = pair();
		await openPage(page, "dhcp4", "Kea DHCPv4");
		await page.waitForTimeout(1000);
		assert.equal(await page.locator("#view .kea-pair").count(), 0);
		state.replies.getPairDetails = refused;
		await box("bad").waitFor({ timeout: 15000 });
		ok("the editor warns only when the nodes differ");

		/* ---- an edit that came in meanwhile ---- */

		state.replies.getPairDetails = pair();
		await openPage(page, "dhcp4", "Kea DHCPv4");
		await fieldInput(page, "Domain Name").fill("mine.example");

		const other = await page.context().newPage();
		const theirs = FIXTURE.replace(/"valid-lifetime": *\d+/, "\"valid-lifetime\": 4321");

		assert.notEqual(theirs, FIXTURE);
		await interceptServiceCalls(other, state);
		await writeRawConfig(other, "dhcp4", theirs);

		await footerButton(page, "Save").click();
		await expectNotification(page, "nothing was saved. The file was changed while this page was open");
		assert.equal(await fieldInput(page, "Domain Name").inputValue(), "mine.example", "the form keeps what was typed");
		assert.equal(await readRawConfig(other, "dhcp4"), theirs);
		ok("a page does not undo what was written while it was open");

		await footerButton(page, "Reset").click();
		await page.waitForFunction(() => !Array.from(document.querySelectorAll("#view input")).some((node) => node.value === "mine.example"));
		await fieldInput(page, "Domain Name").fill("mine.example");
		await footerButton(page, "Save").click();
		await expectNotification(page, "configuration saved");

		const saved = await readRawConfig(other, "dhcp4");

		assert.match(saved, /"valid-lifetime": 4321/);
		assert.match(saved, /mine\.example/);
		await other.close();
		ok("after a reset the change can be made on top of the other one");
	}
	finally {
		state.replies = {};
		await writeRawConfig(page, "dhcp4", original);
	}

	console.log("all pair checks passed");
});
