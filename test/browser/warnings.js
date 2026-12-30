#!/usr/bin/env node
/*
 * End-to-end test of what the pages say beyond the check of the Kea binary.
 *
 * - Overview names a log file that a daemon writes, which the list of
 *   messages cannot show; the Log Output field of the Global settings tab
 *   moves the loggers to syslog and changes nothing else.
 * - A configuration that Kea accepts and will not start with is saved, and
 *   the Configuration page, the DHCPv4 page and Overview say so. That the
 *   save succeeds also shows that the Kea binary of the target accepts the
 *   file.
 * - Save & Apply asks before it reloads a running daemon with such a file.
 * - A file that listens on an interface without retries for the sockets is
 *   warned about, and the two fields of the Global settings tab end that.
 * - Overview and Services say when a running daemon could not open a
 *   socket, and show the state of high availability.
 * - The Services page shows what dnsmasq serves and offers no way to stop it.
 *
 * No daemon is started, stopped or reloaded: the test answers the calls
 * that would do so itself, and where a running daemon is needed it tells
 * the page that kea-dhcp4 is running and what that daemon says about
 * itself. It rewrites /etc/kea/kea-dhcp4.conf while it
 * runs and puts the original back. See lib.js for the environment
 * variables.
 */
"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const {
	openPage, screenshot, waitForModal, main, footerButton, expectNotification,
	openRawEditor, readRawConfig, writeRawConfig, interceptServiceCalls, fieldRow, fieldInput, openTab
} = require("./lib.js");
const { loadModule } = require("../js/luci-loader.js");

const model = loadModule("kea.model");

const FIXTURE = fs.readFileSync(path.join(__dirname, "..", "fixtures", "kea-dhcp4-rich.conf"), "utf8");
const LEASE_FILE = "/tmp/kea-leases4.csv";

let step = 0;

function ok(message) {
	console.log("ok " + (++step) + " - " + message);
}

function parse(content) {
	const parsed = model.parseConfig(content);

	assert.equal(parsed.error, null);

	return parsed.config;
}

/* The fixture with one thing changed. */
function variant(edit) {
	const config = parse(FIXTURE);

	edit(config.Dhcp4);

	return model.serialize(config);
}

/* As in the files shipped with Kea: the logger writes to a file. */
const FILE_LOGGER = variant((root) => {
	root.loggers[0]["output-options"][0].output = "kea-dhcp4.log";
});

/* A file that listens on an interface and does not retry: what the form wrote before 0.9.0. */
const NO_RETRIES = variant((root) => {
	delete root["interfaces-config"]["service-sockets-max-retries"];
	delete root["interfaces-config"]["service-sockets-retry-wait-time"];
});

/* Kea 3 accepts this in its check and refuses to start with it. */
const LEASES_IN_TMP = variant((root) => {
	root["lease-database"].name = LEASE_FILE;
});

function startWarnings(page) {
	return page.locator("#view .kea-start-warnings", { hasText: LEASE_FILE });
}

async function openGlobal(page) {
	await openPage(page, "dhcp4", "Kea DHCPv4");
	await page.locator("#view h3", { hasText: "br-lan" }).first().waitFor();
	await openTab(page, "Global settings");
}

main(async (page) => {
	const state = { blocked: [], running: false };
	const original = await readRawConfig(page, "dhcp4");

	await interceptServiceCalls(page, state);

	try {
		/* ---- a log file, and the field that moves the loggers to syslog ---- */

		await writeRawConfig(page, "dhcp4", FILE_LOGGER);
		await openPage(page, "overview", "Kea DHCP");

		const fileNote = page.locator("#view .kea-log-outputs li",
			{ hasText: "kea-dhcp4 writes its log to the file /var/log/kea/kea-dhcp4.log" });

		await fileNote.waitFor();
		await screenshot(page, "warnings-log-file");
		ok("Overview names the log file that kea-dhcp4 writes");

		await openGlobal(page);

		const output = fieldRow(page, "Log Output").locator("select");

		assert.equal(await output.inputValue(), "kea-dhcp4.log");
		assert.equal(await output.locator("option:checked").textContent(), "File: kea-dhcp4.log");
		await output.selectOption("syslog");
		await footerButton(page, "Save").click();
		await expectNotification(page, "configuration saved");
		assert.ok(model.deepEqual(parse(await readRawConfig(page, "dhcp4")), parse(FIXTURE)),
			"only the output of the logger changed");
		ok("the Log Output field moves the logger to syslog and changes nothing else");

		await openPage(page, "overview", "Kea DHCP");
		await page.locator("#view h3", { hasText: "Recent Log Messages" }).waitFor();
		await page.locator("#view .kea-loading").first().waitFor({ state: "detached" });
		assert.equal(await page.locator("#view .kea-log-outputs li", { hasText: "kea-dhcp4 writes" }).count(), 0);
		ok("Overview no longer lists a log file for kea-dhcp4");

		/* ---- a file Kea accepts and will not start with ---- */

		await openRawEditor(page, "dhcp4");
		await page.locator("#view textarea").fill(LEASES_IN_TMP);
		await footerButton(page, "Save").click();
		await expectNotification(page, "does not start with it");
		assert.ok(model.deepEqual(parse(await readRawConfig(page, "dhcp4")), parse(LEASES_IN_TMP)));
		ok("the file is saved, with a warning: Kea accepts a lease file outside /var/lib/kea in its check");

		await startWarnings(page).waitFor();
		assert.match(await startWarnings(page).textContent(), /is not in \/var\/lib\/kea/);
		await screenshot(page, "warnings-configuration");
		ok("the Configuration page shows the warning with the validation result");

		await openPage(page, "dhcp4", "Kea DHCPv4");
		await startWarnings(page).waitFor();
		await screenshot(page, "warnings-dhcp4");
		ok("the DHCPv4 page shows it above the tabs");

		await openPage(page, "overview", "Kea DHCP");
		await startWarnings(page).waitFor();
		await screenshot(page, "warnings-overview");
		ok("Overview shows it next to the result of the check");

		/* ---- Save & Apply asks before it reloads a running daemon ---- */

		state.running = true;

		await openGlobal(page);
		await fieldInput(page, "Renew Timer").fill("601");
		await footerButton(page, "Save & Apply").click();
		await waitForModal(page);
		assert.match(await page.locator(".modal").textContent(), /kea-dhcp4 is running, and it is expected to stop/);
		assert.ok((await page.locator(".modal").textContent()).includes(LEASE_FILE));
		await screenshot(page, "warnings-reload", true);
		await page.locator(".modal button", { hasText: /^Cancel$/ }).click();
		await expectNotification(page, "configuration saved, not applied");
		assert.deepEqual(state.blocked, [], "nothing was reloaded");
		assert.equal(parse(await readRawConfig(page, "dhcp4")).Dhcp4["renew-timer"], 601);
		ok("Save & Apply saves, asks before the reload, and does not reload when the answer is no");

		await openGlobal(page);
		await fieldInput(page, "Renew Timer").fill("602");
		await footerButton(page, "Save & Apply").click();
		await waitForModal(page);
		await page.locator(".modal button", { hasText: /^Reload anyway$/ }).click();
		await expectNotification(page, "the reload failed");
		assert.deepEqual(state.blocked, [ "setInitAction" ], "the reload was asked for once");
		ok("with the answer yes it goes on to the reload");

		/* ---- a reload that worked says what was done besides Kea ---- */

		const applyAnyway = async (renew) => {
			state.blocked = [];
			await openGlobal(page);
			await fieldInput(page, "Renew Timer").fill(renew);
			await footerButton(page, "Save & Apply").click();
			await waitForModal(page);
			await page.locator(".modal button", { hasText: /^Reload anyway$/ }).click();
		};

		state.actions = { setInitAction: { result: true, cluster_firewall: true } };
		await applyAnyway("603");
		await expectNotification(page, "configuration saved and applied. ha-cluster was told to bring its firewall rules up to date");
		assert.deepEqual(state.blocked, [ "setInitAction" ]);
		ok("when the backend called ha-cluster for its firewall rules, the report says so");

		state.actions = { setInitAction: { result: true, cluster_firewall: false } };
		await applyAnyway("604");
		/* Two notifications; expectNotification() clears them all, so it comes last. */
		await page.locator(".alert-message", { hasText: "ha-cluster could not bring its firewall rules up to date" })
			.first().waitFor({ timeout: 30000 });
		assert.doesNotMatch(await page.locator(".alert-message", { hasText: "configuration saved and applied." })
			.first().textContent(), /ha-cluster/);
		await expectNotification(page, "configuration saved and applied.");
		ok("a failure of ha-cluster is a warning, and Kea is still reported as reloaded");

		/* ---- a node whose partner cannot stand in ---- */

		const said = [];

		state.actions = { setInitAction: (args) => {
			said.push(args.anyway);

			return args.anyway ? { result: true } : { result: false, reason: "partner-away" };
		} };

		const alone = page.locator(".modal", { hasText: "cannot stand in for this one at the moment" });

		await applyAnyway("605");
		await alone.waitFor();
		await screenshot(page, "warnings-alone", true);
		await alone.locator("button", { hasText: /^Cancel$/ }).click();
		await expectNotification(page, "configuration saved, not applied");
		assert.deepEqual(said, [ false ]);
		assert.equal(parse(await readRawConfig(page, "dhcp4")).Dhcp4["renew-timer"], 605);

		await applyAnyway("606");
		await alone.waitFor();
		await alone.locator("button", { hasText: /^Reload anyway$/ }).click();
		await expectNotification(page, "configuration saved and applied.");
		assert.deepEqual(said, [ false, false, true ]);
		ok("where the partner cannot stand in the page asks, and does what the user says");

		/* LuCI has one dialog: what it shows itself takes the place of the question. */
		for (const instead of [ true, false ]) {
			said.length = 0;
			await applyAnyway(instead ? "607" : "608");
			await alone.waitFor();
			await page.evaluate((show) => document.defaultView.L.require("ui").then((ui) => show ? ui.showModal("Another dialog", []) : ui.hideModal()), instead);
			await expectNotification(page, "configuration saved, not applied");
			await page.waitForFunction(() => !document.getElementById("view").inert);
			assert.deepEqual(said, [ false ]);
			assert.equal(await page.locator(".modal", { hasText: "Another dialog" }).count(), instead ? 1 : 0);
			await page.evaluate(() => document.defaultView.L.require("ui").then((ui) => ui.hideModal()));
		}

		ok("a question that another dialog replaces, or that is hidden, is a no, and the page takes input again");

		/* A restart reaches every daemon, whether its file changed or not. */
		await openPage(page, "services", "Kea Services");
		said.length = 0;

		const restart = page.locator("#view .cbi-section", { hasText: "Init Service" }).locator("button", { hasText: /^Restart$/ });

		/* The file is still the one that Kea does not start with, and nobody was told of it here. */
		await restart.click();
		await page.locator(".modal", { hasText: "kea-dhcp4 is running, and it is expected to stop" }).waitFor();
		await page.locator(".modal button", { hasText: /^Cancel$/ }).click();
		await page.locator(".modal").waitFor({ state: "hidden" });
		assert.deepEqual(said, []);

		await writeRawConfig(page, "dhcp4", FIXTURE);
		await openPage(page, "services", "Kea Services");
		await restart.click();
		await alone.waitFor();
		await alone.locator("button", { hasText: /^Cancel$/ }).click();
		await alone.waitFor({ state: "hidden" });
		assert.deepEqual(said, [ false ]);
		await restart.click();
		await alone.waitFor();
		await alone.locator("button", { hasText: /^Restart anyway$/ }).click();
		await expectNotification(page, "Kea init action completed.");
		assert.deepEqual(said, [ false, false, true ]);
		ok("the same before a restart on the Services page");

		state.actions = {};

		state.running = false;
		state.blocked = [];

		/* ---- sockets at boot ---- */

		await writeRawConfig(page, "dhcp4", NO_RETRIES);
		await openPage(page, "dhcp4", "Kea DHCPv4");

		const listenWarning = page.locator("#view .kea-listen-warnings");

		await listenWarning.waitFor();
		assert.match(await listenWarning.textContent(), /Kea is to listen on br-lan/);
		ok("a file that listens on an interface without retries for the sockets is warned about");

		await openTab(page, "Global settings");
		await fieldInput(page, "Socket Retries").fill("60");
		await fieldInput(page, "Socket Retry Wait").fill("2000");
		await screenshot(page, "warnings-socket-retries");
		await footerButton(page, "Save").click();
		await expectNotification(page, "configuration saved");

		assert.ok(model.deepEqual(parse(await readRawConfig(page, "dhcp4")), parse(FIXTURE)),
			"only the two parameters were added");
		await openPage(page, "dhcp4", "Kea DHCPv4");
		await page.locator("#view h3", { hasText: "br-lan" }).first().waitFor();
		assert.equal(await listenWarning.count(), 0);
		ok("the two fields of the Global settings tab set the retries, and the warning is gone");

		/* ---- what a running daemon says ---- */

		state.running = true;
		state.replies = { getDaemonState: { daemons: { dhcp4: {
			reachable: true, uptime: 30, serving: true,
			sockets: { status: "failed", errors: [ "the interface br-lan is not running" ] },
			ha: []
		} } } };

		await openPage(page, "overview", "Kea DHCP");

		const deaf = page.locator("#view .kea-not-listening");

		await deaf.waitFor();
		assert.match(await deaf.textContent(), /kea-dhcp4: the interface br-lan is not running/);
		assert.equal(await page.locator("#view .kea-daemon-bad").count(), 1);
		await screenshot(page, "warnings-not-listening");
		ok("Overview names a running daemon that could not open a socket, with Kea's reason");

		await openPage(page, "services", "Kea Services");

		const dhcp4Row = page.locator("#view tr", { has: page.locator("small", { hasText: /^kea-dhcp4$/ }) });

		await dhcp4Row.waitFor();
		assert.match(await dhcp4Row.textContent(), /Running.*Socket error.*the interface br-lan is not running/);
		ok("the Services page shows it next to Running");

		state.replies = { getDaemonState: { daemons: { dhcp4: {
			reachable: true, uptime: 30, serving: true,
			sockets: { status: "ready", errors: [] },
			ha: [ {
				mode: "hot-standby",
				local: { name: "a", role: "primary", state: "hot-standby" },
				remote: { name: "b", role: "standby", state: "hot-standby", in_touch: true, interrupted: false, age: 0 }
			} ]
		} } } };

		await openPage(page, "overview", "Kea DHCP");

		const healthy = page.locator("#view .kea-daemon-ok");

		await healthy.waitFor();
		assert.match(await healthy.textContent(), /Running, listening/);
		assert.match(await healthy.textContent(),
			/High availability \(hot-standby\): this server, a, is primary and in the state hot-standby\. Its partner b is standby/);
		assert.equal(await deaf.count(), 0);
		await screenshot(page, "warnings-ha-state");
		ok("a daemon that listens is shown as such, with the state of high availability");

		/* A pair that is still synchronizing: not a failure, and not serving yet. */
		state.replies = { getDaemonState: { daemons: { dhcp4: {
			reachable: true, uptime: 5, serving: false,
			sockets: { status: "ready", errors: [] },
			ha: [ {
				mode: "hot-standby",
				local: { name: "a", role: "primary", state: "ready" },
				remote: { name: "b", role: "standby", state: "waiting", in_touch: true, interrupted: false, age: 2 }
			} ]
		} } } };

		await openPage(page, "overview", "Kea DHCP");

		const waiting = page.locator("#view .kea-daemon-wait");

		await waiting.waitFor();
		assert.match(await waiting.textContent(), /does not answer clients at the moment/);
		assert.equal(await deaf.count(), 0, "no alarm while high availability synchronizes");
		ok("a pair that is still synchronizing is shown as not serving yet, without an alarm");

		state.running = false;
		state.replies = {};

		/* ---- a file of which a user who may only read is shown nothing ---- */

		state.replies = { getConfigRaw: {
			result: true, name: "dhcp4", path: "/etc/kea/kea-dhcp4.conf", content: "", withheld: true, masked: true,
			revision: "1", valid: false, validation: "error at 3.5-12 [hidden]", warnings: []
		} };

		await openPage(page, "configuration", "Kea Configuration");
		await page.locator("#view .kea-withheld").waitFor();
		assert.match(await page.locator("#view .kea-withheld").textContent(), /Only a user who may change the file gets to see it/);
		assert.equal(await page.locator("#view textarea").inputValue(), "");
		await openPage(page, "dhcp4", "Kea DHCPv4");
		await page.locator("#view .alert-message", { hasText: "error at 3.5-12 [hidden]" }).first().waitFor();
		assert.equal(await page.locator("#view .cbi-section input").count(), 0);
		await screenshot(page, "warnings-withheld");
		ok("a file with a secret and an error is told as such, and not as an empty one");
		state.replies = {};

		/* ---- a change that waits on top of one nobody knows of ---- */

		const item = { name: "dhcp4", kind: "file" };

		state.replies = {
			getWaiting: { waiting: [ item ] },
			getWaitingRaw: { waiting: [ { ...item, path: "/etc/kea/kea-dhcp4.conf", was: "{ }", now: "{ 1 }", revision: "1", warnings: [], unsure: true } ] }
		};

		await openPage(page, "services", "Kea Services");
		await page.locator('#indicators [data-indicator="kea-changes"]').click();
		await page.locator(".modal .kea-unsure").waitFor();
		await waitForModal(page);
		assert.deepEqual(await page.locator(".modal button").allInnerTexts(), [ "Close", "Save & Apply" ]);
		await page.locator(".modal button", { hasText: /^Close$/ }).click();
		ok("the dialog says when Kea runs with a still older file, and offers no way back to what it does not have");

		/* A user who may only read: the call for the texts is refused. */
		state.denied = [ "getWaitingRaw" ];
		await page.locator('#indicators [data-indicator="kea-changes"]').click();
		await page.locator(".modal .kea-waiting").waitFor();
		await waitForModal(page);
		assert.deepEqual(await page.locator(".modal button").allInnerTexts(), [ "Close" ]);
		await page.locator(".modal button", { hasText: /^Close$/ }).click();
		state.denied = [];
		ok("a user who may only read gets no buttons there");

		/* ---- the router is away for a moment ---- */

		state.lost = [ "getWaiting", "getWaitingRaw" ];
		await footerButton(page, "Save & Apply").click();
		await expectNotification(page, "The router gave no answer in time");
		await page.locator('#indicators [data-indicator="kea-changes"]').click();
		await expectNotification(page, "The router gave no answer in time");
		assert.equal(await page.locator('#indicators [data-indicator="kea-changes"]').count(), 1);
		state.lost = [];
		ok("without an answer nobody is told that nothing waits, and the note stays");

		state.running = true;
		state.blocked = [];
		await openPage(page, "dhcp4", "Kea DHCPv4");
		state.lost = [ "getServices" ];
		await footerButton(page, "Save & Apply").click();
		await expectNotification(page, "so nothing was applied");
		assert.equal(await page.locator(".alert-message", { hasText: "not running" }).count(), 0);
		assert.deepEqual(state.blocked, []);
		await openPage(page, "services", "Kea Services");
		await page.locator("#view .kea-unanswered").waitFor();

		for (const [ route, heading, method, guess ] of [
			[ "services", "Kea Services", "getStatus", /Missing|Unavailable/ ],
			[ "configuration", "Kea Configuration", "getConfigList", /No Kea config files were found/ ],
			[ "leases", "Kea Leases", "getLeases", /No lease file yet|No leases/ ],
			[ "import-dnsmasq", "Import dnsmasq Static Leases", "importDnsmasqDryRun", /No static leases were found/ ],
			[ "overview", "Kea DHCP", "getLeases", /Kea keeps no leases yet/ ]
		]) {
			state.lost = [ method ];
			await openPage(page, route, heading);
			await page.locator("#view .kea-unanswered").first().waitFor();
			assert.doesNotMatch(await page.locator("#view").textContent(), guess);
		}

		state.lost = [];
		await openPage(page, "services", "Kea Services");
		assert.equal(await page.locator("#view .kea-unanswered").count(), 0);
		state.running = false;
		ok("nor that a service is stopped of which nobody knows");

		/* ---- a daemon that was switched off on a node of a pair ---- */

		const mine = { me: "0123456789abcdef", problems: [ { node: "0123456789abcdef", item: "services", code: "not-applied", level: "wait" } ] };

		state.running = true;
		state.blocked = [];
		state.actions = { setInitAction: { result: true } };
		state.replies = {
			getWaiting: { waiting: [ { name: "dhcp6", kind: "off" } ] },
			getWaitingRaw: { waiting: [ { name: "dhcp6", kind: "off" } ] },
			getPair: mine,
			getPairDetails: mine
		};
		await openPage(page, "services", "Kea Services");
		await footerButton(page, "Save & Apply").click();
		await expectNotification(page, "Kea: configuration saved and applied.");
		assert.deepEqual(state.blocked, [ "setInitAction" ]);
		assert.equal(await page.locator(".alert-message", { hasText: "services:" }).count(), 0);
		ok("a daemon that was switched off on a node of a pair is applied, and no daemon is called services");

		/* ---- a reload is for all daemons ---- */

		const doomed = { name: "dhcp6", kind: "file", path: "/etc/kea/kea-dhcp6.conf", was: "{ }", now: "{ 1 }", revision: "1", unsure: false,
			warnings: [ { code: "lease-path", effect: "no-start", detail: "/tmp/other.leases" } ] };

		state.replies = { getWaiting: { waiting: [ item, doomed ] }, getWaitingRaw: { waiting: [ { ...doomed, name: "dhcp4", warnings: [] }, doomed ] } };

		/* One that is switched off is to stop, and nobody is asked about it. */
		state.on = [];
		state.blocked = [];
		await openPage(page, "dhcp4", "Kea DHCPv4");
		await footerButton(page, "Save & Apply").click();
		await page.waitForTimeout(2000);
		assert.equal(await page.locator(".modal").isVisible(), false);
		assert.deepEqual(state.blocked, [ "setInitAction" ]);
		state.on = [ "dhcp6" ];

		for (const press of [
			async () => {
				await openPage(page, "dhcp4", "Kea DHCPv4");
				await footerButton(page, "Save & Apply").click();
			},
			async () => {
				await openPage(page, "services", "Kea Services");
				await page.locator("#view button", { hasText: /^Restart$/ }).first().click();
			}
		]) {
			state.blocked = [];
			await press();
			await waitForModal(page);
			assert.match(await page.locator(".modal").textContent(), /kea-dhcp6 is running, and it is expected to stop/);
			assert.doesNotMatch(await page.locator(".modal").textContent(), /kea-dhcp4 is running/);
			await page.locator(".modal button", { hasText: /^Cancel$/ }).click();
			await page.locator(".modal").waitFor({ state: "hidden" });
			assert.deepEqual(state.blocked, []);
		}

		state.on = [];
		ok("before a reload or a restart stops another daemon the user is asked, too");

		/* Somebody broke a file by hand, and no note tells of that one. */
		state.replies = {
			getWaiting: { waiting: [ { name: "dhcp_ddns", kind: "on" } ] }, getWaitingRaw: { waiting: [ { name: "dhcp_ddns", kind: "on" } ] },
			getPairDetails: { problems: [] },
			getConfigRaw: {
				result: true, name: "dhcp4", path: "/etc/kea/kea-dhcp4.conf", content: "{ \"Dhcp4\": {", revision: "1",
				valid: false, validation: "kea-dhcp4.conf:1.12: syntax error, unexpected end of file", warnings: []
			}
		};
		state.blocked = [];
		await openPage(page, "dhcp4", "Kea DHCPv4");
		await page.locator("#view .alert-message", { hasText: "cannot be parsed" }).first().waitFor();
		await footerButton(page, "Save & Apply").click();
		await waitForModal(page);
		assert.match(await page.locator(".modal").textContent(),
			/kea-dhcp4 is running, and its configuration file does not pass the check of Kea.*unexpected end of file/s);
		await screenshot(page, "warnings-refused");
		await page.locator(".modal button", { hasText: /^Cancel$/ }).click();
		await page.locator(".modal").waitFor({ state: "hidden" });
		assert.deepEqual(state.blocked, []);
		ok("and before it stops one whose file somebody broke by hand");
		state.replies = {};
		state.actions = {};
		state.running = false;

		/* ---- a router that takes longer than LuCI waits ---- */

		state.lost = [ "saveConfig" ];
		await openRawEditor(page, "dhcp4");
		await page.locator("#view textarea").fill("{ \"Dhcp4\": { } }\n");
		await footerButton(page, "Save").click();
		await expectNotification(page, "The router gave no answer in time");
		state.lost = [];
		ok("a save that gets no answer is told, and not passed over");

		/* The form of an empty file, saved, would replace the whole configuration. */
		state.lost = [ "getConfigRaw" ];
		await openPage(page, "dhcp4", "Kea DHCPv4");
		await page.locator("#view .alert-message", { hasText: "so the file is not shown" }).waitFor();
		assert.equal(await page.locator("#view .cbi-tabmenu li").count(), 0);
		assert.equal(await page.locator("#view input[type=text]").count(), 0);
		assert.doesNotMatch(await page.locator("#view").textContent(), /cannot be parsed/);
		state.blocked = [];
		await footerButton(page, "Save & Apply").click();
		await page.waitForTimeout(1000);
		assert.deepEqual(state.blocked, []);
		state.lost = [];
		await footerButton(page, "Reset").click();
		await page.locator("#view .cbi-tabmenu li").first().waitFor();
		assert.equal(await page.locator("#view .alert-message", { hasText: "so the file is not shown" }).count(), 0);
		ok("a file that the router did not send is told, and there is no empty form to be saved");

		await openRawEditor(page, "dhcp4");

		const shown = await page.locator("#view textarea").inputValue();
		const chosen = page.locator("#view select").first();

		state.lost = [ "getConfigRaw" ];
		await chosen.selectOption("dhcp6");
		await expectNotification(page, "so the file is not shown");
		assert.deepEqual([ await chosen.inputValue(), await page.locator("#view textarea").inputValue() ], [ "dhcp4", shown ]);
		state.lost = [];
		ok("and the text on the Configuration page is that of the file it names");

		/* ---- the Services page ---- */

		await openPage(page, "services", "Kea Services");

		const dnsmasq = page.locator("#view table.kea-conflicts tr", {
			has: page.locator("strong", { hasText: /^dnsmasq$/ })
		});

		await dnsmasq.waitFor();
		assert.match(await dnsmasq.locator(".kea-serves").textContent(), /DNS/);
		await screenshot(page, "warnings-services");
		ok("the Services page says that dnsmasq serves DNS");

		/* dnsmasq is the DNS server: its DHCP is switched off per interface, on LuCI's own page. */
		assert.equal(await dnsmasq.locator("button", { hasText: /^(Stop|Disable autostart)$/ }).count(), 0);
		assert.equal(await page.locator("#view table.kea-conflicts button", { hasText: /^(Stop|Disable autostart)$/ }).count(), 0);
		assert.equal(await page.locator("#view a", { hasText: "Network > Interfaces" }).getAttribute("href"),
			"/cgi-bin/luci/admin/network/network");
		ok("the Services page offers no Stop or Disable for dnsmasq and odhcpd, and points to the DHCP settings of the interfaces");
	}
	finally {
		state.running = false;
		state.replies = {};
		state.lost = [];
		state.denied = [];

		if (await readRawConfig(page, "dhcp4") !== original)
			await writeRawConfig(page, "dhcp4", original);
	}

	console.log("all warning checks passed");
});
