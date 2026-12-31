#!/usr/bin/env node
/*
 * Test of a change that is saved and not applied: LuCI tells it at the top of
 * every page, shows it, applies it and takes it back, and Save & Apply applies
 * it also when nothing new is to be saved.
 *
 * The test runs a real kea-dhcp4 with a configuration of its own that has no
 * interface to listen on, so it serves nobody. The file, the switches and the
 * state of the service are put back in the end.
 */
"use strict";

const assert = require("node:assert/strict");

const {
	BASE_URL, openPage, screenshot, waitForModal, main, footerButton, expectNotification,
	openRawEditor, readRawConfig, writeRawConfig, fieldInput
} = require("./lib.js");

const config = (lifetime) => JSON.stringify({ Dhcp4: {
	"interfaces-config": { interfaces: [] },
	"control-socket": { "socket-type": "unix", "socket-name": "/var/run/kea/kea4-ctrl-socket" },
	"lease-database": { type: "memfile", persist: false },
	"valid-lifetime": lifetime,
	subnet4: [ { id: 1, subnet: "192.0.2.0/24", pools: [ { pool: "192.0.2.10 - 192.0.2.20" } ] } ]
} }, null, "\t") + "\n";

let step = 0;

function ok(message) {
	console.log("ok " + (++step) + " - " + message);
}

/* A call to the backend with the session of the page */
function call(page, method, params) {
	return page.evaluate(([ name, args ]) => document.defaultView.L.require("rpc").then((rpc) => rpc.declare({
		object: "luci.kea", method: name, params: Object.keys(args)
	}).apply(null, Object.values(args))), [ method, params || {} ]);
}

main(async (page) => {
	const original = await readRawConfig(page, "dhcp4");
	const before = (await call(page, "getServices")).services;
	const note = page.locator('#indicators [data-indicator="kea-changes"]');
	const waiting = async () => (await call(page, "getWaiting")).waiting.map((item) => item.name + ":" + item.kind);
	const running = async (name) => ((await call(page, "getServices")).services[name] || {}).running === true;
	const until = async (what, test) => {
		for (let i = 0; i < 40; i++) {
			if (await test())
				return;

			await page.waitForTimeout(500);
		}

		throw new Error("not in time: " + what);
	};
	const openNote = async () => {
		await note.click();
		await page.locator(".modal .kea-waiting").waitFor();
		await waitForModal(page);
	};

	try {
		for (const name of Object.keys(before))
			await call(page, "setService", { name, enabled: name === "dhcp4" });

		await call(page, "setInitAction", { action: "stop", anyway: true });
		await until("kea-dhcp4 is stopped", async () => !(await running("dhcp4")));
		await openRawEditor(page, "dhcp4");
		await page.locator("#view textarea").fill(config(1000));
		await footerButton(page, "Save").click();
		await expectNotification(page, "configuration saved. The service is not running; start it from the Services page.");
		assert.equal(await note.count(), 0);
		await footerButton(page, "Save & Apply").click();
		await expectNotification(page, "kea-dhcp4 is switched on and does not run; start it from the Services page.");
		ok("while Kea is stopped the pages say that it has to be started, and nothing waits");

		await call(page, "setInitAction", { action: "restart", anyway: true });
		await until("kea-dhcp4 runs", () => running("dhcp4"));
		await openPage(page, "dhcp4", "Kea DHCPv4");
		await page.waitForTimeout(1500);
		assert.equal(await note.count(), 0);
		ok("with everything applied there is no note");

		/* ---- Save, then Save & Apply, as it did nothing until 0.17.4 ---- */

		await page.locator("#view .cbi-tabmenu a", { hasText: "Global settings" }).first().click();
		await fieldInput(page, "Valid Lifetime").fill("2000");
		await footerButton(page, "Save").click();
		await expectNotification(page, "configuration saved, not applied yet");
		await note.waitFor();
		assert.equal(await note.textContent(), "Unsaved Changes: Kea");
		assert.deepEqual(await waiting(), [ "dhcp4:file" ]);
		ok("a saved change is told at the top of the page");

		await page.goto(BASE_URL + "/cgi-bin/luci/admin/system/system", { waitUntil: "domcontentloaded" });
		await note.waitFor();
		await screenshot(page, "waiting-other-page", true);
		ok("and on a page that has nothing to do with Kea");

		/*
		 * As in luci-rs, whose pages have no header of LuCI: a page of another
		 * application must not ask, and one of Kea has the note above its content.
		 */
		const openWithout = async (route) => {
			const url = BASE_URL + "/cgi-bin/luci/admin/" + route;
			const strip = async (one) => {
				const response = await one.fetch();
				const html = await response.text();

				assert.match(html, /id="indicators"/);
				await one.fulfill({ response, body: html.replace(/id="indicators"/g, "") });
			};

			await page.route(url, strip);
			await page.goto(url, { waitUntil: "domcontentloaded" });
			await page.unroute(url, strip);
		};
		const ownNote = page.locator("#kea-note button");
		let asked = 0;
		const count = (request) => { asked += (request.postData() || "").split('"getWaiting"').length - 1; };

		page.on("request", count);
		await openWithout("system/system");
		await page.locator("#view .cbi-map").waitFor();
		await page.waitForTimeout(1500);
		assert.equal(asked, 0);
		assert.equal(await note.count() + await ownNote.count(), 0);
		await openWithout("services/kea/leases");
		await ownNote.waitFor();
		assert.ok(asked > 0);
		page.off("request", count);
		assert.equal(await note.count(), 0);
		assert.equal(await ownNote.textContent(), "Unsaved Changes: Kea");
		await ownNote.click();
		await page.locator(".modal .kea-waiting").waitFor();
		await waitForModal(page);
		await page.locator(".modal button", { hasText: /^Close$/ }).click();
		await page.goto(BASE_URL + "/cgi-bin/luci/admin/system/system", { waitUntil: "domcontentloaded" });
		await note.waitFor();
		assert.equal(await ownNote.count(), 0);
		ok("without the header of LuCI only the pages of Kea ask, and have the note above their content");

		await openNote();
		assert.match(await page.locator(".modal .kea-changes").textContent(), /-\s*"valid-lifetime": 1000,?\+\s*"valid-lifetime": 2000/);
		await screenshot(page, "waiting-dialog", true);
		await page.locator(".modal button", { hasText: /^Close$/ }).click();
		assert.deepEqual(await waiting(), [ "dhcp4:file" ]);
		ok("a click shows what changed");

		/* A page of LuCI that has nothing to be changed: to it, nobody may change anything. */
		await page.goto(BASE_URL + "/cgi-bin/luci/admin/status/logs/syslog", { waitUntil: "domcontentloaded" });
		await note.waitFor();
		await openNote();
		assert.deepEqual(await page.locator(".modal button").allInnerTexts(), [ "Close", "Save & Apply", "Revert" ]);
		await page.locator(".modal button", { hasText: /^Close$/ }).click();
		ok("with the same buttons on a page that only shows something");

		for (const [ route, heading ] of [ [ "dhcp4", "Kea DHCPv4" ], [ "configuration", "Kea Configuration" ] ]) {
			await openPage(page, route, heading);

			if (route === "configuration") {
				await page.locator("#view textarea").waitFor();
				await writeRawConfig(page, "dhcp4", config(3000));
				await note.waitFor();
			}

			await footerButton(page, "Save & Apply").click();
			await expectNotification(page, "configuration saved and applied");
			await note.waitFor({ state: "detached" });
			assert.deepEqual(await waiting(), []);
			assert.equal(await running("dhcp4"), true);
			ok(route + ": Save & Apply with nothing new to save applies what was saved before");

			await footerButton(page, "Save & Apply").click();
			await expectNotification(page, "no changes to save or to apply");
		}

		ok("and says so when nothing waits either");

		/* ---- the buttons of the dialog ---- */

		await writeRawConfig(page, "dhcp4", config(4000));
		await openNote();
		await page.locator(".modal button", { hasText: /^Save & Apply$/ }).click();
		await expectNotification(page, "configuration saved and applied");
		await note.waitFor({ state: "detached" });
		ok("the dialog applies the change");

		await writeRawConfig(page, "dhcp4", config(5000));
		await openNote();
		await Promise.all([
			page.waitForNavigation({ waitUntil: "domcontentloaded" }),
			page.locator(".modal button", { hasText: /^Revert$/ }).click()
		]);
		assert.equal(await readRawConfig(page, "dhcp4"), config(4000));
		assert.deepEqual(await waiting(), []);
		assert.equal(await note.count(), 0);
		ok("and takes it back");

		await openPage(page, "dhcp4", "Kea DHCPv4");
		await page.locator("#view .cbi-tabmenu a", { hasText: "Global settings" }).first().click();
		await fieldInput(page, "Valid Lifetime").fill("4500");
		await footerButton(page, "Save & Apply").dblclick();
		await expectNotification(page, "configuration saved and applied");
		assert.equal(await page.locator(".alert-message", { hasText: "nothing was saved" }).count(), 0);
		assert.equal(JSON.parse(await readRawConfig(page, "dhcp4")).Dhcp4["valid-lifetime"], 4500);
		ok("a double click on Save & Apply saves and applies once");

		/* ---- the switches of the daemons ---- */

		await openPage(page, "services", "Kea Services");
		await call(page, "setService", { name: "dhcp_ddns", enabled: true });
		await openPage(page, "services", "Kea Services");
		await note.waitFor();
		assert.deepEqual(await waiting(), [ "dhcp_ddns:on" ]);
		await openNote();
		assert.match(await page.locator(".modal .kea-waiting").textContent(), /is switched on and does not run yet/);
		await page.locator(".modal button", { hasText: /^Close$/ }).click();
		await footerButton(page, "Save & Apply").click();
		await expectNotification(page, "configuration saved and applied");
		await until("kea-dhcp-ddns runs", () => running("dhcp_ddns"));
		assert.deepEqual(await waiting(), []);
		ok("Save & Apply on the Services page starts a daemon that was switched on before");

		const row = page.locator("#view tr", { has: page.locator("small", { hasText: /^kea-dhcp-ddns$/ }) });
		/* One that still waits when this ends goes on by itself. */
		const slow = (route) => setTimeout(() => route.continue().catch(() => {}), 700);

		/* A router that needs its time: the page is still at work when it says "applied". */
		await call(page, "setService", { name: "dhcp_ddns", enabled: false });
		await openPage(page, "services", "Kea Services");
		await page.route(/\/ubus\/?(\?.*)?$/, slow);
		await footerButton(page, "Save & Apply").click();
		await expectNotification(page, "configuration saved and applied");
		assert.equal(await page.locator("#view").evaluate((node) => node.inert), true);
		await row.locator("input[type=checkbox]").check();
		await footerButton(page, "Save").click();
		await expectNotification(page, "Kea service settings saved, not applied yet");
		assert.deepEqual(await waiting(), [ "dhcp_ddns:on" ]);
		await page.unroute(/\/ubus\/?(\?.*)?$/, slow);
		await page.waitForFunction(() => !document.getElementById("view").inert);
		await footerButton(page, "Save & Apply").click();
		await expectNotification(page, "configuration saved and applied");
		await until("kea-dhcp-ddns runs", () => running("dhcp_ddns"));
		ok("a Save right after Save & Apply is none of the same click");

		await row.locator("input[type=checkbox]").uncheck();
		await footerButton(page, "Save").click();
		await expectNotification(page, "Kea service settings saved, not applied yet");
		await openNote();
		assert.match(await page.locator(".modal .kea-waiting").textContent(), /is switched off, and that is not applied yet/);
		await page.locator(".modal button", { hasText: /^Save & Apply$/ }).click();
		await expectNotification(page, "configuration saved and applied");
		await row.locator("span", { hasText: /^Stopped$/ }).waitFor();
		assert.equal(await running("dhcp_ddns"), false);
		ok("the dialog stops one that was switched off, and the page shows it");

		await openPage(page, "services", "Kea Services");
		await row.locator("input[type=checkbox]").check();
		await footerButton(page, "Save").click();
		await expectNotification(page, "Kea service settings saved, not applied yet");
		await row.locator("input[type=checkbox]").uncheck();
		await footerButton(page, "Save").click();
		await expectNotification(page, "Kea service settings saved. Kea runs with them already.");
		await note.waitFor({ state: "detached" });
		ok("a switch that is set back needs nothing, and nobody is told to start a Kea that runs");
	}
	finally {
		await call(page, "setInitAction", { action: "stop", anyway: true });

		for (const name of Object.keys(before))
			await call(page, "setService", { name, enabled: before[name].enabled });

		await writeRawConfig(page, "dhcp4", original);

		if (Object.values(before).some((service) => service.running))
			await call(page, "setInitAction", { action: "start", anyway: true });
	}

	assert.equal(await readRawConfig(page, "dhcp4"), original);
	ok("the file is as it was");
});
