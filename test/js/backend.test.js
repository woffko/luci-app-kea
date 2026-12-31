// SPDX-License-Identifier: Apache-2.0

"use strict";

/*
 * What the pages say of a call that the router did not answer, and of what is
 * saved and not in force. The modules run with stand-ins for LuCI: "handlers" has
 * the reply of every call by its method, or a function that gives it.
 */

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { loadPage } = require("./luci-loader.js");

const RESOURCES = path.join(__dirname, "..", "..", "luci-app-kea", "htdocs", "luci-static", "resources");

const TIMEOUT = () => Promise.reject(new Error("XHR request timed out"));
const DENIED = () => Promise.reject(new Error("RPC call to luci.kea/x failed with error -32002: Access denied"));
/* ubus ended the call with an error. LuCI adds where it noticed that. */
const ubus = (code) => Symbol.for("ubus " + code);
const STATUS = ubus(7);
const failed = (text) => new Error(text + "\n  at ClassConstructor.handleCallReply (http://192.0.2.1/luci-static/resources/rpc.js:15:3)");
const HTTP = (code, text) => () => Promise.reject(failed("RPC call to luci.kea/x failed with error " + code + ": " + text));

/* Text of the nodes that E() made, without the markup */
function textOf(node) {
	if (node == null || node === "")
		return "";

	if (Array.isArray(node))
		return node.map(textOf).join(" ");

	return typeof node === "object" && "children" in node ? textOf(node.children) : String(node);
}

const GOOD = { result: true, content: "{}", revision: "1", valid: true, validation: "", warnings: [] };

function harness(handlers) {
	const told = [];
	const asked = [];
	const events = [];
	const halted = [];
	const reply = (method, args) => {
		/* Kea accepts every file, unless a test says otherwise. */
		const handler = method === "getConfigRaw" && !(method in handlers) ? GOOD : handlers[method];

		/* The backend looks itself whether Kea runs, and does nothing otherwise. */
		if (method === "setInitAction" && args[2] && handlers.runs && !Object.values(handlers.runs()).some((service) => service.running)) {
			halted.push(args[0]);

			return Promise.resolve({ result: false, stopped: true });
		}

		asked.push(method);

		return Promise.resolve(typeof handler === "function" ? handler(...args) : handler);
	};
	/* Without "reject" LuCI gives the default of "expect" for a ubus status other than 0. */
	const declare = (options) => (...args) => reply(options.method, args).then((answer) => {
		if (typeof answer !== "symbol")
			return answer;

		if (options.reject)
			throw failed("RPC call to luci.kea/" + options.method + " failed with ubus code " + Symbol.keyFor(answer).slice(5) + ": Request timeout");

		return Object.values(options.expect)[0];
	});
	const env = {
		rpc: { declare },
		ui: {
			addNotification: (title, node, kind) => told.push({ text: textOf(node), kind }),
			createHandlerFn: (self, fn) => (typeof fn === "string" ? self[fn] : fn).bind(self),
			hideModal: () => {},
			showModal: (title, nodes) => events.push(textOf(nodes))
		},
		changes: {
			isDenied: (err) => /-32002|ubus code 6\b/.test((err && err.message) || err),
			ask: () => ("getWaiting" in handlers ? reply("getWaiting", []) : Promise.resolve([])),
			refresh: () => ("refresh" in handlers ? reply("refresh", []) : Promise.resolve([]))
		},
		dialogs: {
			ask: (...args) => Promise.resolve("ask" in handlers ? handlers.ask(...args) : true),
			isAsking: () => false,
			renderChanges: (lines) => "CHANGES " + lines.length + (lines.length === 1 ? " " + lines[0].text : "")
		},
		pair: { refusal: () => "refused" },
		poll: { add: () => {} },
		pairbox: { mount: () => {} },
		L: {
			resolveDefault: (promise, value) => Promise.resolve(promise).catch(() => value),
			hasViewPermission: () => true,
			url: (path) => path
		},
		window: { setTimeout: (fn) => setImmediate(fn), location: { reload: () => events.push("reload") } },
		document: {
			dispatchEvent: (event) => events.push(event.name), addEventListener: () => {},
			getElementById: (id) => (id === "view" ? handlers.page || null : null), activeElement: null, body: {}
		},
		CustomEvent: function(name) {
			this.name = name;
		}
	};

	env.backend = loadPage("kea.backend", env);

	return {
		told, asked, events, env, halted,
		backend: env.backend,
		last: () => told[told.length - 1].text,
		count: (method) => asked.filter((one) => one === method).length
	};
}

function servicesPage(handlers, services) {
	const page = harness({ getStatus: {}, getDaemonState: {}, setService: true, getServices: services, ...handlers });

	page.view = loadPage("view.kea.services", page.env);
	page.view.renderContent = () => {};
	page.view.answered = true;
	page.view.services = services;
	page.view.pendingServices = { dhcp6: false };

	return page;
}

/* The page Import, and "press" for its button and the yes after it */
function importPage(page) {
	const view = loadPage("view.kea.import-dnsmasq", page.env);
	let ended;

	page.env.dialogs.confirm = (title, message, label, act) => {
		ended = act();
	};
	view.redraw = () => {};
	view.press = () => {
		ended = null;

		return Promise.resolve(view.commit()).then(() => ended);
	};

	return view;
}

const ON = { enabled: true, running: true };
const IDLE = { enabled: true, running: false };
const FILE = { name: "dhcp4", kind: "file", revision: "1" };

test("the page takes no input until the last save has ended", async () => {
	const node = {
		inert: false, style: {}, attributes: {},
		setAttribute: (name, value) => { node.attributes[name] = value; },
		removeAttribute: (name) => { delete node.attributes[name]; },
		contains: (other) => other === field
	};
	const field = { focus: () => { focused++; } };
	const held = () => [ node.inert, node.style.opacity === "0.6", "aria-busy" in node.attributes ];
	const page = harness({ page: node });
	const view = {};
	const ends = [];
	const save = () => new Promise((resolve, reject) => ends.push({ resolve, reject }));
	const turn = () => new Promise((resolve) => setImmediate(resolve));
	let focused = 0;

	page.env.document.activeElement = field;

	const first = page.backend.saveOnce(view, false, save);

	assert.deepEqual(held(), [ true, true, true ]);
	assert.equal(page.backend.saveOnce(view, false, save), first, "a second click is the same click");

	const second = page.backend.saveOnce(view, true, save);

	page.env.document.activeElement = page.env.document.body;
	await turn();
	assert.equal(ends.length, 1, "Save & Apply waits for the Save");
	ends[0].resolve();
	await turn();
	assert.deepEqual([ ends.length, held() ], [ 2, [ true, true, true ] ], "and the page is held for both");

	/* Also a save that fails gives the page back. */
	ends[1].reject(new Error("failed"));
	await assert.rejects(second, /failed/);
	await turn();
	assert.deepEqual([ held(), focused, view.keaSaving ], [ [ false, false, false ], 1, null ]);

	/* And the next one is a new one. */
	page.backend.saveOnce(view, true, save);
	await turn();
	assert.deepEqual([ ends.length, held() ], [ 3, [ true, true, true ] ]);
	ends[2].resolve();
	await turn();
	assert.deepEqual(held(), [ false, false, false ]);
});

test("a switch that is set again while the former one is saved stays to be saved", async () => {
	const page = servicesPage({
		getServices: { services: { dhcp6: { enabled: false, running: true } } },
		setService: () => {
			page.view.pendingServices.dhcp6 = true;

			return true;
		}
	}, { dhcp6: ON });

	assert.equal(await page.view.savePendingServices(true), true);
	assert.deepEqual(page.view.pendingServices, { dhcp6: true });
});

test("without an answer nobody says that the service is not running", async () => {
	/* The first question fails: nothing is asked for. */
	let page = harness({ getServices: TIMEOUT, getWaitingRaw: [ FILE ], getPairDetails: {} });

	assert.equal(await page.backend.applyConfigs([ "dhcp4" ], {}), false);
	assert.match(page.last(), /configuration saved.*gave no answer in time.*nothing was applied/);
	assert.equal(page.told.length, 1);
	assert.equal(page.told[0].kind, "danger");
	assert.equal(page.count("setInitAction"), 0);

	/* The same for what waits, the state of the pair, and the services. */
	for (const failing of [ "getServices", "getWaitingRaw", "getPairDetails" ]) {
		page = harness({ getServices: { dhcp4: ON }, getWaitingRaw: [ FILE ], getPairDetails: {}, [failing]: TIMEOUT });
		assert.equal(await page.backend.applyWaiting(), false, failing);
		assert.match(page.last(), /gave no answer in time.*nothing was applied/, failing);
		assert.equal(page.told.length, 1, failing);
		assert.equal(page.count("setInitAction"), 0, failing);
	}

	/* The next ones, before the files are looked at and after it: nobody could be asked about them. */
	let calls = 0;

	for (const good of [ 1, 2 ]) {
		calls = 0;
		page = harness({ getServices: () => (calls++ < good ? { dhcp4: ON } : TIMEOUT()), getWaitingRaw: [ FILE ] });
		assert.equal(await page.backend.applyConfigs([ "dhcp4" ], {}), false);
		assert.match(page.last(), /gave no answer in time.*nothing was applied/);
		assert.equal(page.count("setInitAction"), 0);
	}

	/* The last one fails: Kea was told already. */
	let told = false;

	page = harness({
		getServices: () => (told ? TIMEOUT() : { dhcp4: ON }), getWaitingRaw: [ FILE ],
		setInitAction: () => {
			told = true;

			return { result: true };
		}
	});
	assert.equal(await page.backend.applyConfigs([ "dhcp4" ], {}), false);
	assert.match(page.last(), /Kea was told to read its files.*not known/);
	assert.equal(page.told.length, 1);
	assert.equal(page.told[0].kind, "warning");
	assert.deepEqual(page.events, [ "kea-applied" ]);
});

test("Kea is not told to read its files when nobody knows whether it would stop", async () => {
	const page = harness({ getWaitingRaw: TIMEOUT, setInitAction: { result: true } });
	const result = await page.backend.reloadKea("restart");

	assert.equal(result.unanswered, true);
	assert.equal(result.result, false);
	assert.match(result.error, /nothing was applied/);
	assert.equal(page.count("setInitAction"), 0);
});

test("who may not see the files is told what waits all the same", async () => {
	const page = harness({
		getWaitingRaw: () => Promise.reject(new Error("failed with error -32002: Access denied")),
		getWaiting: [ { name: "dhcp4", kind: "file" } ]
	});

	assert.deepEqual(await page.backend.getWaiting(), { items: [ { name: "dhcp4", kind: "file" } ], full: false });
});

test("a saved file is told as one that waits when nobody answers", async () => {
	for (const [ handlers, expected ] of [
		[ { getServices: TIMEOUT, refresh: null }, /not applied yet/ ],
		[ { getServices: { dhcp4: ON }, refresh: null }, /not applied yet/ ],
		[ { getServices: { dhcp4: IDLE }, refresh: null }, /is not running/ ],
		[ { getServices: TIMEOUT, refresh: [ FILE ] }, /not applied yet/ ],
		[ { getServices: TIMEOUT, refresh: [] }, /^kea-dhcp4: configuration saved\.$/ ],
		[ { getServices: { dhcp4: ON }, refresh: [] }, /runs with it already/ ],
		[ { getServices: { dhcp4: IDLE }, refresh: [] }, /is not running/ ]
	]) {
		const page = harness(handlers);

		assert.equal(await page.backend.tellSaved("dhcp4"), true);
		assert.match(page.last(), expected);
		assert.equal(/not running/.test(page.last()), expected.source === "is not running");
	}
});

test("a daemon that was switched on before is looked at after the reload of another one", async () => {
	const waiting = [ FILE, { name: "dhcp6", kind: "on" } ];
	const services = (dhcp6) => ({ dhcp4: ON, dhcp6, ctrl_agent: { enabled: false, running: false } });
	const run = async (after, items) => {
		let now = services(IDLE);
		const page = harness({
			getServices: () => now, getWaitingRaw: items,
			setInitAction: () => {
				now = after;

				return { result: true };
			}
		});

		return [ await page.backend.applyConfigs([ "dhcp4" ], {}), page.last() ];
	};

	let [ done, said ] = await run(services(IDLE), waiting);

	assert.equal(done, false);
	assert.match(said, /^kea-dhcp6: the service is not running after the reload/);

	[ done, said ] = await run(services(ON), waiting);
	assert.equal(done, true);
	assert.match(said, /saved and applied/);

	/* One that was off before and did not wait is nobody's concern here. */
	[ done ] = await run(services(IDLE), [ FILE ]);
	assert.equal(done, true);

	/* Two of them, and each named once */
	[ done, said ] = await run({ dhcp4: IDLE, dhcp6: IDLE }, waiting);
	assert.equal(done, false);
	assert.match(said, /^kea-dhcp4, kea-dhcp6: the service/);
});

test("switches that are saved: what they need is told by what is so now", async () => {
	const pair = (dhcp4) => ({ dhcp4, dhcp6: { enabled: false, running: false } });

	for (const [ services, waiting, expected ] of [
		[ pair(ON), [], /Kea runs with them already/ ],
		[ pair(IDLE), [], /Start Kea manually when ready/ ],
		[ pair(ON), [ { name: "dhcp6", kind: "off" } ], /not applied yet/ ],
		/* Another file waits, and none of the switches */
		[ pair(ON), [ FILE ], /Kea runs with them already/ ],
		[ pair(ON), null, /not applied yet/ ],
		[ TIMEOUT, [], /^Kea service settings saved\.$/ ],
		/* One that ended by itself is there for procd, and does not wait. */
		[ { dhcp4: ON, dhcp6: IDLE }, [], /saved\. kea-dhcp6 is switched on and does not run: restart Kea/ ],
		[ { dhcp4: IDLE, dhcp6: ON, dhcp_ddns: IDLE }, [], /saved\. kea-dhcp4, kea-dhcp-ddns is switched on/ ]
	]) {
		/* What the page had before says the contrary. */
		const page = servicesPage({ getServices: services, refresh: waiting }, pair(services === TIMEOUT || services.dhcp4 === ON ? IDLE : ON));

		assert.equal(await page.view.savePendingServices(false), true);
		assert.match(page.last(), expected);
		assert.equal(page.told.length, 1);
		assert.deepEqual(page.view.pendingServices, {});
	}
});

test("a switch the router gave no answer for is not told as refused", async () => {
	const before = { dhcp4: ON, dhcp6: ON };
	let page = servicesPage({ setService: TIMEOUT, getServices: before }, before);

	assert.equal(await page.view.savePendingServices(false), false);
	assert.match(page.last(), /gave no answer in time.*may still carry this out/);
	assert.deepEqual(page.view.pendingServices, { dhcp6: false }, "the switch stays as the user set it");

	/* It was carried out: to set the switch back is a change then. */
	const off = { enabled: false, running: true };

	page = servicesPage({ setService: TIMEOUT, getServices: { dhcp4: ON, dhcp6: off } }, before);
	assert.equal(await page.view.savePendingServices(false), false);
	assert.deepEqual([ page.view.pendingServices, page.view.services.dhcp6 ], [ {}, off ]);
	page.view.setPendingService("dhcp6", true);
	assert.deepEqual(page.view.pendingServices, { dhcp6: true });

	page = servicesPage({ setService: false, getServices: before }, before);
	assert.equal(await page.view.savePendingServices(false), false);
	assert.match(page.last(), /Failed to save/);
	assert.equal(page.told.length, 1);
});

test("one switch that is refused, and one without an answer", async () => {
	const before = { dhcp4: ON, dhcp6: ON };
	let page = servicesPage({ setService: (name) => (name === "dhcp4" ? false : TIMEOUT()), getServices: before }, before);

	page.view.pendingServices = { dhcp4: false, dhcp6: false };
	assert.equal(await page.view.savePendingServices(false), false);
	assert.match(page.last(), /kea-dhcp4: Failed to save.*kea-dhcp6: The router gave no answer in time/);
	assert.equal(page.told.length, 1);

	/* "Nothing was changed" is said of the one it is true for. */
	const code = (number) => () => Promise.reject(new Error(`RPC call to luci.kea/setService failed with ubus code ${number}: x`));

	page = servicesPage({ setService: (name) => code(name === "dhcp4" ? 5 : 4)(), getServices: before }, before);
	page.view.pendingServices = { dhcp4: false, dhcp6: false };
	assert.equal(await page.view.savePendingServices(false), false);
	assert.match(page.last(), /^kea-dhcp4: The router has carried this out.*kea-dhcp6: Nothing was changed/);

	/* The same reason is said once for both. */
	page = servicesPage({ setService: TIMEOUT, getServices: before }, before);
	page.view.pendingServices = { dhcp4: false, dhcp6: false };
	assert.equal(await page.view.savePendingServices(false), false);
	assert.match(page.last(), /^kea-dhcp4, kea-dhcp6: The router gave no answer in time/);
	assert.equal(page.last().split("gave no answer").length, 2);

	/* The others are saved, and the note at the top has to tell it. */
	page = servicesPage({ setService: (name) => name === "dhcp4", refresh: [], getServices: before }, before);
	page.view.pendingServices = { dhcp4: false, dhcp6: false };
	assert.equal(await page.view.savePendingServices(false), false);
	assert.equal(page.count("refresh"), 1);
	assert.match(page.last(), /^kea-dhcp6: Failed to save/, "and which one was not");
});

test("Save & Apply of the switches does not start a Kea that was stopped meanwhile", async () => {
	for (const [ services, expected, actions ] of [
		[ { dhcp4: IDLE }, /Start Kea manually/, 0 ],
		[ TIMEOUT, /not applied yet/, 0 ],
		[ { dhcp4: ON }, /init action completed/, 1 ]
	]) {
		const page = servicesPage({
			getServices: services, getWaitingRaw: [], setInitAction: { result: true }, refresh: [ { name: "dhcp6", kind: "off" } ]
		}, { dhcp4: ON });

		await page.view.saveAndApply();
		assert.match(page.last(), expected);
		assert.equal(page.told.length, 1);
		assert.equal(page.count("setInitAction"), actions);
	}
});

test("without an answer the page goes on showing the services as they were", async () => {
	const page = servicesPage({ getServices: TIMEOUT, getStatus: TIMEOUT }, { dhcp4: ON });

	page.view.status = { init_installed: true };
	page.view.daemons = { dhcp4: { reachable: true } };
	page.view.pendingServices = { dhcp4: true };
	await page.view.refresh();
	assert.deepEqual(page.view.services, { dhcp4: ON });
	assert.deepEqual([ page.view.status, page.view.daemons ], [ { init_installed: true }, { dhcp4: { reachable: true } } ]);
	assert.deepEqual(page.view.pendingServices, { dhcp4: true }, "nobody knows whether the router has it");
	assert.equal(page.view.answered, false);
	assert.match(textOf(page.view.renderInitSection()), /gave no answer in time/);

	page.env.rpc = null;

	const other = servicesPage({ getServices: { dhcp4: IDLE } }, { dhcp4: ON });

	await other.view.refresh();
	assert.deepEqual(other.view.services, { dhcp4: IDLE });
	assert.doesNotMatch(textOf(other.view.renderInitSection()), /gave no answer/);
});

test("a dnsmasq that gave no answer is not told as failed", async () => {
	let page = servicesPage({ setConflictAction: TIMEOUT }, { dhcp4: ON });

	await page.view.handleConflictAction("dnsmasq", "restart");
	assert.match(page.last(), /gave no answer in time/);

	page = servicesPage({ setConflictAction: false }, { dhcp4: ON });
	await page.view.handleConflictAction("dnsmasq", "restart");
	assert.match(page.last(), /Service action failed/);
});

test("the page Setup shows the note, and says what a running kea-dhcp4 needs", async () => {
	const written = { result: true, reason: "written" };

	for (const [ reply, waiting, running, expected ] of [
		[ written, [ FILE ], true, /not applied yet/ ],
		[ written, [], false, /start kea-dhcp4 on the Services page/ ],
		[ written, [], true, /runs with it already/ ],
		[ written, null, true, /not applied yet/ ],
		[ written, null, false, /start kea-dhcp4 on the Services page/ ],
		[ TIMEOUT, [], true, /gave no answer in time/ ]
	]) {
		const page = harness({ setupFromDnsmasq: reply, refresh: waiting });
		const view = loadPage("view.kea.setup", page.env);

		view.running = running;
		view.reload = () => Promise.resolve();
		await view.handleWrite(false);
		assert.ok(page.count("refresh") > 0);
		assert.match(page.last(), expected);
	}
});

test("the page Setup is drawn again, and goes by kea-dhcp4 as it is then", async () => {
	for (const [ after, waiting, running, expected, says ] of [
		/* Another file waits. */
		[ ON, [ { name: "dhcp6", kind: "file" } ], true, /runs with it already/, false ],
		[ IDLE, [ { name: "dhcp6", kind: "file" } ], false, /start kea-dhcp4 on the Services page/, true ],
		/* Nobody answers any more: it is told by what was known. */
		[ TIMEOUT, null, true, /not applied yet/, false ]
	]) {
		const page = harness({
			setupFromDnsmasq: { result: true, reason: "written" }, refresh: waiting, getStatus: {}, nodes: {},
			getServices: after === TIMEOUT ? TIMEOUT : { dhcp4: after }
		});
		const view = loadPage("view.kea.setup", page.env);
		let drawn = "";

		/* What the page had before says the contrary, when the router answers. */
		view.running = after === IDLE || after === TIMEOUT;
		view.node = { replaceChildren: (node) => (drawn += textOf(node)) };
		await view.handleWrite(false);
		assert.match(page.last(), expected);
		assert.equal(view.running, running);
		assert.equal(/kea-dhcp4 is not running/.test(drawn), says);
		assert.match(drawn, /Kea Setup/);
	}
});

test("why the leases were not moved", async () => {
	for (const [ reason, expected ] of [ [ "kea-not-running", /does not answer: start it first/ ], [ "no leases", /were not moved: no leases/ ] ]) {
		const page = harness({ moveDnsmasqLeases: { result: false, reason } });

		await loadPage("view.kea.setup", page.env).handleMoveLeases();
		assert.match(page.last(), expected);
	}
});

test("a call that ubus ended with an error is one without an answer", async () => {
	for (const failing of [ "getServices", "getPairDetails" ]) {
		const page = harness({ getServices: { dhcp4: ON }, getWaitingRaw: [ FILE ], getPairDetails: {}, [failing]: STATUS });

		assert.equal(await page.backend.applyWaiting(), false, failing);
		assert.match(page.last(), /gave no answer in time.*nothing was applied/, failing);
	}

	await assert.rejects(harness({ getPairDetails: DENIED, getPair: STATUS }).backend.askPair());

	let page = servicesPage({ getServices: STATUS }, { dhcp4: ON });

	await page.view.refresh();
	assert.deepEqual([ page.view.answered, page.view.services ], [ false, { dhcp4: ON } ]);

	page = servicesPage({ setService: STATUS, setConflictAction: STATUS, getServices: STATUS }, { dhcp4: ON });
	await page.view.savePendingServices(false);
	assert.match(page.last(), /gave no answer in time/);
	await page.view.handleConflictAction("dnsmasq", "restart");
	assert.match(page.last(), /gave no answer in time/);
});

/* Every call that changes something, as the pages make it: [ METHOD, PRESS, what else is asked ] */
const WRITES = [
	[ "saveConfig", (page) => page.backend.saveConfig("dhcp4", "{}", "1") ],
	[ "restoreBackup", (page) => page.backend.restoreBackup("dhcp4", "20260101T000000Z") ],
	[ "reserveLease", (page) => page.backend.reserveLease("dhcp4", "00:00:5e:00:53:01", "192.0.2.10", "") ],
	[ "revertWaiting", (page) => page.backend.revertWaiting([ FILE ]) ],
	[ "setPair", (page) => page.backend.setPair("start", null).then((reply) => page.backend.notify(reply.error)) ],
	[ "setupFromDnsmasq", (page) => loadPage("view.kea.setup", page.env).handleWrite(false) ],
	[ "moveDnsmasqLeases", (page) => loadPage("view.kea.setup", page.env).handleMoveLeases() ],
	[ "importDnsmasqCommit", (page) => {
		const view = importPage(page);

		view.setPreview({ entries: [ { key: "a:dhcp4", selectable: true, selected: true } ] });

		return view.press();
	}, { importDnsmasqDryRun: { entries: [] } } ],
	[ "setInitAction", (page) => page.view.handleInitAction("stop") ],
	[ "setInitAction", (page) => page.view.handleInitAction("reload") ],
	[ "setInitAction", (page) => page.backend.applyConfig("dhcp4", [], true) ],
	[ "setService", (page) => page.view.savePendingServices(false) ],
	[ "setConflictAction", (page) => page.view.handleConflictAction("dnsmasq", "restart") ]
];

test("a call that failed is told as what it is", async () => {
	const done = /The router has carried this out, but its answer did not come through/;
	const partly = /met an error while it carried this out \(RPC call to luci\.kea\/\w+ failed with ubus code 9: Request timeout\), and a part of it may be done/;
	const maybe = /gave no answer in time \([^()]+\)\. It may still carry this out/;
	const none = /(Nothing was changed|not applied): the router did not take the request \([^()]+\)\./;
	const expired = Object.assign(failed("Login session is expired"), { name: "SessionError" });

	for (const [ method, press, more ] of WRITES)
		for (const [ reply, expected ] of [
			[ ubus(5), done ], [ ubus(9), partly ], [ ubus(7), maybe ], [ ubus(10), maybe ], [ TIMEOUT, maybe ], [ HTTP(-32003, "Timeout"), maybe ],
			[ ubus(1), none ], [ ubus(2), none ], [ ubus(3), none ], [ ubus(4), none ], [ ubus(6), none ], [ ubus(8), none ],
			[ HTTP(-32000, "Object not found"), none ], [ HTTP(-32000, "ubus call timed out"), maybe ], [ HTTP(-32601, "Method not found"), none ], [ HTTP(-32700, "Parse error"), none ],
			[ DENIED, /(Nothing was changed|not applied): this user has no permission for it\./ ],
			[ () => Promise.reject(expired), /(Nothing was changed|not applied): the login has expired\./ ]
		]) {
			const page = servicesPage({ getServices: { dhcp4: ON }, getWaitingRaw: [], ...more, [method]: reply }, { dhcp4: ON });
			const label = method + " " + String(typeof reply === "function" ? expected : reply.description);

			await press(page);
			assert.match(text(page), expected, label);
			assert.equal([ done, partly, maybe, none ].filter((one) => one.test(text(page))).length, [ done, partly, maybe, none ].includes(expected) ? 1 : 0, label);
			assert.doesNotMatch(text(page), /handleCallReply|Failed|failed\.|not reserved|were not moved|completed/, label);
		}
});

test("every call of a page fails when ubus says that it did", () => {
	const files = fs.readdirSync(RESOURCES, { recursive: true }).filter((name) => name.endsWith(".js"));
	let calls = 0;

	for (const file of files)
		for (const [ declared ] of fs.readFileSync(path.join(RESOURCES, file), "utf8").matchAll(/rpc\.declare\(\{[^]*?\}\)/g)) {
			calls++;
			assert.match(declared, /reject: true/, file + ": without it LuCI gives the page an empty answer in place of the error");
		}

	assert.ok(calls > 30, String(calls));
});

test("what was saved stays told as saved when it could not be applied", async () => {
	/* As luci-rs does it, for a call its list does not have yet. */
	const REFUSED = () => Promise.reject(new Error("RPC call to luci.kea/getWaiting failed with ubus code 6: Permission denied"));
	const DENY = /^kea-dhcp4: configuration saved, but not applied: this user has no permission for it\.$/;

	for (const [ handlers, expected ] of [
		[ { setInitAction: DENIED }, DENY ],
		[ { getServices: DENIED }, DENY ],
		[ { getWaitingRaw: DENIED, getWaiting: DENIED }, DENY ],
		[ { getWaitingRaw: ubus(6), getWaiting: REFUSED }, /^kea-dhcp4: configuration saved, but not applied: the router did not take the request \(.* ubus code 6: .*\)\.$/ ],
		[ { getWaitingRaw: ubus(6), getWaiting: TIMEOUT }, /^kea-dhcp4: configuration saved\. The router gave no answer in time .*, so nothing was applied\./ ],
		[ { setInitAction: TIMEOUT }, /^kea-dhcp4: configuration saved\. The router gave no answer in time.*may still carry this out/ ],
		[ { setInitAction: { result: false } }, /^kea-dhcp4: configuration saved, but the reload failed\.$/ ]
	]) {
		const page = harness({ getServices: { dhcp4: ON }, getWaitingRaw: [], saveConfig: { result: true, warnings: [] }, ...handlers });

		await page.backend.write("dhcp4", "{}", true, "1");
		assert.match(text(page), expected);
	}
});

test("a page goes on from its own save that got no answer", async () => {
	for (const [ there, saves, expected ] of [ [ "first", [ "1", "1", "2" ], true ], [ "foreign", [ "1", "1" ], false ] ]) {
		const bases = [];
		const page = harness({
			saveConfig: (name, content, base) => {
				bases.push(base);

				return bases.length === 1 ? TIMEOUT() : base === "2" ? { result: true } : { result: false, changed: true };
			},
			getConfigRaw: { ...GOOD, content: there, revision: "2" }
		});

		assert.equal(await page.backend.saveConfig("dhcp4", "first", "1"), false);
		assert.equal(!!(await page.backend.saveConfig("dhcp4", "second", "1")), expected);
		assert.deepEqual(bases, saves);
		assert.equal(/changed while this page was open/.test(text(page)), !expected);

		/* It is asked for once only. */
		assert.equal(await page.backend.saveConfig("dhcp4", "third", "1"), false);
		assert.deepEqual(bases, [ ...saves, "1" ]);
	}

	/*
	 * The router as it is: [ TEXT, BASE, how it answers, how it tells the file ], a text for
	 * somebody else who writes, or LANDS for a "late" one that is carried out now. And what is
	 * in the file at last.
	 */
	const lost = "lost", never = "never", late = "late", LANDS = {}, THEN_LANDS = "after the look";

	for (const [ label, steps, file, blamed ] of [
		[ "Kea refuses the next one", [ [ "2", "r1", lost ], [ "BAD", "r1" ], [ "3", "r1" ] ], "3", 0 ],
		[ "the router does not tell once what is there", [ [ "2", "r1", lost ], [ "3", "r1", null, TIMEOUT ], [ "3", "r1" ] ], "3", 0 ],
		[ "a later one never arrived", [ [ "2", "r1", lost ], [ "3", "r1", never ], [ "4", "r1" ] ], "4", 0 ],
		[ "none of two was answered", [ [ "2", "r1", lost ], [ "3", "r1", never ], [ "3", "r1", lost ], [ "4", "r1" ] ], "4", 0 ],
		[ "one after another", [ [ "2", "r1", lost ], [ "3", "r1", lost ], [ "4", "r1", lost ], [ "5", "r1" ] ], "5", 0 ],
		[ "a late one", [ [ "2", "r1", late ], LANDS, [ "3", "r1" ] ], "3", 0 ],
		[ "a late one comes when the page has looked", [ [ "2", "r1", lost ], [ "3", "r1", late ], [ "4", "r1", null, THEN_LANDS ] ], "4", 0 ],
		[ "a late one comes when the page has loaded the file", [ [ "2", "r1", lost ], [ "3", "r1", late ], LANDS, [ "4", "r2" ] ], "4", 0 ],
		[ "the lock was taken", [ [ "2", "r1", lost ], [ "3", "r1", "busy" ], [ "3", "r1" ] ], "3", 0 ],
		[ "it is undone", [ [ "2", "r1", lost ], [ "1", "r1" ] ], "1", 0 ],
		[ "somebody else wrote since", [ [ "2", "r1", lost ], "5", [ "3", "r1" ] ], "5", 1 ],
		[ "somebody else wrote between two of them", [ [ "2", "r1", lost ], "5", [ "3", "r3", lost ], [ "4", "r1" ] ], "3", 1 ],
		[ "somebody put a text back that the page has seen", [ [ "2", "r1", lost ], [ "BAD", "r1" ], "5", "2", [ "6", "r1" ] ], "2", 1 ],
		[ "the page has seen what came of one, and somebody wrote the text of another",
			[ [ "2", "r1", lost ], [ "3", "r1", never ], [ "BAD", "r1" ], "3", [ "6", "r1" ] ], "3", 1 ],
		[ "the page has loaded the file since, and somebody put the text back", [ [ "2", "r1", lost ], "5", "2", [ "6", "r3" ] ], "2", 1 ]
	]) {
		let at = 1, there = "1", how, look, coming = null;
		const write = (content) => {
			there = content;

			return { result: true, revision: "r" + (++at) };
		};
		const land = () => {
			if (coming && coming.base === "r" + at)
				write(coming.content);
			coming = null;
		};
		const page = harness({
			getConfigRaw: () => {
				const told = { ...GOOD, content: there, revision: "r" + at };

				if (look === THEN_LANDS)
					land();

				return look === TIMEOUT ? TIMEOUT() : told;
			},
			saveConfig: (name, content, base) => {
				if (how === never)
					return TIMEOUT();

				if (how === "busy")
					return { result: false, error: "another change of the Kea configuration is in progress" };

				if (base !== "r" + at)
					return how === lost ? TIMEOUT() : { result: false, changed: true };

				if (how === late) {
					coming = { content, base };

					return TIMEOUT();
				}

				const reply = content === "BAD" ? { result: false, error: "Kea says no" } : write(content);

				return how === lost ? TIMEOUT() : reply;
			}
		});

		for (const step of steps) {
			if (step === LANDS)
				land();
			else if (typeof step === "string")
				write(step);
			else {
				[ how, look ] = step.slice(2);
				await page.backend.saveConfig("dhcp4", step[0], step[1]);
			}
		}

		assert.equal(there, file, label);
		assert.equal(page.told.filter((one) => /changed while this page was open/.test(one.text)).length, blamed, label);
		assert.equal(/did not tell what is in it \(XHR request timed out\)\. Save again/.test(text(page)), steps.some((step) => step[3] === TIMEOUT), label);
	}

	/* An answer that has no file is no word of what is in it, but one that is gone is a change. */
	for (const [ reply, expected ] of [
		[ { result: false, error: "failed to read the config file" }, /did not tell what is in it \(failed to read the config file\)\. Save again/ ],
		[ { result: false, missing: true, error: "config file does not exist" }, /by another program, or by this page itself when it got no answer\. Reset the page/ ]
	]) {
		const other = harness({ saveConfig: (name, content) => (content === "first" ? TIMEOUT() : { result: false, changed: true }), getConfigRaw: reply });

		await other.backend.saveConfig("dhcp4", "first", "1");
		assert.equal(await other.backend.saveConfig("dhcp4", "second", "1"), false);
		assert.match(other.last(), expected);
	}

	/* A router that refuses the revision it has just told is asked no more. */
	const odd = harness({ saveConfig: (name, content) => (content === "first" ? TIMEOUT() : { result: false, changed: odd.count("saveConfig") < 9 }),
		getConfigRaw: { ...GOOD, content: "first", revision: "2" } });

	await odd.backend.saveConfig("dhcp4", "first", "1");
	assert.equal(await odd.backend.saveConfig("dhcp4", "second", "1"), false);
	assert.equal(odd.count("saveConfig"), 3);

	/* One that was not begun changed nothing. */
	const page = harness({ saveConfig: (name, content) => (content === "first" ? DENIED() : { result: false, changed: true }) });

	await page.backend.saveConfig("dhcp4", "first", "1");
	await page.backend.saveConfig("dhcp4", "second", "1");
	assert.equal(page.count("getConfigRaw"), 0);
});

test("what was undone after a save without an answer is saved, and not told as nothing", async () => {
	for (const lost of [ true, false ]) {
		const saves = [];
		const page = await rawEditor({
			getConfigRaw: { result: true, content: "{ }", revision: "r1" },
			saveConfig: (name, content) => (saves.push(content), saves.length === 1 ? (lost ? TIMEOUT() : DENIED()) : { result: true, revision: "r2" })
		});

		page.view.textarea.value = '{ "a": 1 }';
		await page.view.save(false);
		page.view.textarea.value = "{ }";
		await page.view.save(false);
		assert.deepEqual(saves, lost ? [ '{ "a": 1 }', "{ }" ] : [ '{ "a": 1 }' ]);
		assert.equal(/There are no changes to save/.test(text(page)), !lost);
	}

	for (const unsure of [ true, false ]) {
		const page = harness({ getConfigRaw: { result: true, content: "{}", revision: "r1" }, getStatus: {}, getNetworkInterfaces: {}, nodes: {} });
		const view = loadPage("kea.editor", { ...page.env, widgets: { notice: () => null }, hatab: {} }).createView("dhcp4").prototype;
		let written = 0;

		page.backend.isUnsure = (name, revision) => unsure && name === "dhcp4" && revision === "r1";
		view.setConfig(await page.backend.getConfig("dhcp4"));
		view.buildConfig = () => view.config;
		view.write = () => Promise.resolve(written++);
		await view.saveNow(false);
		assert.equal(written, unsure ? 1 : 0);
	}
});

test("switches that were saved stay told as saved when Kea is not started again", async () => {
	const saved = /^Kea service settings saved/;
	const OFF = { name: "dhcp6", kind: "off" };

	for (const method of [ "setInitAction", "getServices", "getWaitingRaw" ])
		for (const [ reply, expected ] of [
			[ ubus(4), /^Kea service settings saved, but not applied: the router did not take the request/ ],
			[ DENIED, /^Kea service settings saved, but not applied: this user has no permission/ ],
			[ TIMEOUT, /^Kea service settings saved\. The router gave no answer in time/ ]
		]) {
			/* Who may not ask that gets what a reader may see. */
			if (method === "getWaitingRaw" && reply === DENIED)
				continue;

			/* The page asks what runs once when the switch is saved, and again before the restart. */
			let asked = -Infinity;
			const page = servicesPage({
				getWaitingRaw: [ OFF ], refresh: [ OFF ], getPairDetails: {}, setInitAction: { result: true }, setService: () => (asked = 0, true),
				...(method === "getServices" ? {} : { [method]: reply }),
				getServices: () => (method === "getServices" && ++asked > 1 ? (typeof reply === "function" ? reply() : reply) : { dhcp4: ON, dhcp6: ON })
			}, { dhcp4: ON, dhcp6: ON });

			await page.view.saveAndApply();
			assert.match(text(page), expected, method);
			assert.doesNotMatch(text(page), /Nothing was changed/, method);
		}

	let page = servicesPage({ getWaitingRaw: [ OFF ], refresh: [ OFF ], getPairDetails: {}, setInitAction: { result: false } }, { dhcp4: ON, dhcp6: ON });

	await page.view.saveAndApply();
	assert.match(text(page), /^Kea service settings saved, but the restart failed\.$/);

	/* The same in the list of what waits, where nothing else may be in it */
	for (const [ items, reply, expected ] of [
		[ [ { name: "dhcp6", kind: "on" } ], TIMEOUT, saved ],
		[ [ OFF ], DENIED, saved ],
		[ [ OFF ], { result: false }, /^Kea service settings saved, but the reload failed\.$/ ],
		[ [ FILE, { name: "dhcp6", kind: "on" } ], DENIED, /^kea-dhcp4: configuration saved, but not applied/ ]
	]) {
		page = harness({ getServices: { dhcp4: ON, dhcp6: items.some((item) => item.kind === "on") ? IDLE : { enabled: false, running: true } },
			getWaitingRaw: items, getPairDetails: {}, setInitAction: reply });
		await page.backend.applyWaiting();
		assert.match(text(page), expected);
		assert.equal(page.told.length, 1);
	}
});

test("the page is asked for again after a call that failed, and tells the reason in one line", async () => {
	for (const act of [ (view) => view.handleInitAction("stop"), (view) => view.handleConflictAction("dnsmasq", "restart") ]) {
		const page = servicesPage({ setInitAction: { result: false }, setConflictAction: false }, { dhcp4: ON });

		await act(page.view);
		assert.equal(page.count("getServices"), 1);
	}

	const page = harness({ importDnsmasqCommit: { result: false, error: "x", written: [ "dhcp4" ] }, importDnsmasqDryRun: { entries: [] }, refresh: [] });
	const view = importPage(page);

	view.setPreview({ entries: [ { key: "a:dhcp4", selectable: true, selected: true } ] });
	await view.press();
	assert.ok(page.count("refresh") > 0, "one file is written, and waits");

	/* LuCI puts where it noticed that in the lines below. */
	let told = harness({ getServices: () => Promise.reject(failed("no line to the router")) });

	await told.backend.settled("Kea");
	assert.match(told.last(), /no line to the router/);
	assert.doesNotMatch(told.last(), /handleCallReply/);

	told = harness({ getServices: { dhcp4: ON }, getWaitingRaw: [], getPairDetails: {}, setInitAction: { result: true },
		getConfigRaw: () => Promise.reject(failed("no line to the router")), ask: (title, nodes) => (told.question = textOf(nodes), false) });
	await told.backend.reloadKea("reload");
	assert.match(told.question, /no line to the router/);
	assert.doesNotMatch(told.question, /handleCallReply/);

	/* The reload was carried out, and the restart that was to follow it was not begun. */
	told = harness({ getServices: { dhcp4: ON }, getWaitingRaw: [ FILE ], getPairDetails: {}, setInitAction: (action) =>
		(action === "reload" ? { result: true, left: [ "dhcp4" ] } : DENIED()) });
	await told.backend.applyConfigs([ "dhcp4" ], null, null);
	assert.match(text(told), /Kea was not restarted: this user has no permission for it\./);
});

test("the import tells what it wrote, and sends no more than the router takes", async () => {
	const page = harness({ importDnsmasqCommit: { result: false, error: "failed to create a backup", written: [ "dhcp4" ] },
		importDnsmasqDryRun: { entries: [] } });

	const view = importPage(page);
	const entries = (count) => Array.from({ length: count }, (none, at) => ({ key: "host_in_the_office_" + at + ":dhcp4", selectable: true, selected: true }));

	view.setPreview({ entries: entries(3) });
	await view.press();
	assert.match(text(page), /^failed to create a backup {1,2}\| The static leases for kea-dhcp4 were imported before that\.$/);

	view.setPreview({ entries: entries(2700) });
	await view.press();
	assert.equal(page.count("importDnsmasqCommit"), 1);
	assert.match(page.last(), /^Nothing was imported: these are more entries than this page can send at once/);

	view.setPreview({ entries: entries(1800) });
	await view.press();
	assert.equal(page.count("importDnsmasqCommit"), 2);

	await view.report({ result: true, imported: 1, skipped: 203, skipped_entries: [ { key: "a:dhcp4", reason: "no such entry" } ], more: 202 });
	assert.match(page.last(), /Skipped: 203\na:dhcp4: no such entry\n202 more are not listed\.$/);
});

test("the forms and Setup say what an answer that did not come would have told", async () => {
	for (const [ status, expected ] of [ [ {}, false ], [ TIMEOUT, true ], [ ubus(5), true ] ]) {
		const page = harness({ getConfigRaw: { result: true, content: "{}", revision: "1" }, getStatus: status, getNetworkInterfaces: {}, nodes: {} });

		page.env.E = live;

		const view = loadPage("kea.editor", { ...page.env, widgets: { notice: (kind, nodes) => nodes }, hatab: {} }).createView("dhcp4").prototype;

		/* Only the notices are looked at. */
		view.redraw = view.renderNotices;
		view.render(await view.load());
		assert.equal(/no answer in time about its services/.test(textOf(view.noticesNode)), expected);
	}

	for (const [ silent, expected ] of [ [ null, /none; ha-cluster names no pair/ ], [ true, /did not answer about its nodes/ ] ]) {
		const page = harness({});
		const shown = textOf(loadPage("view.kea.setup", page.env).render([ { reason: "dry-run", check: { valid: true } }, {}, {}, silent ]));

		assert.match(shown, expected);
		assert.equal(/High availability/.test(shown), !silent);
	}
});

test("leases that moved in part are told so, and how many are not listed", async () => {
	for (const [ reply, expected ] of [
		[ { result: false, reason: "the hook is gone", added: 5, skipped: [] }, /^5 leases of dnsmasq are now leases of Kea, and the others were not moved: the hook is gone$/ ],
		[ { result: false, reason: "the hook is gone", added: 0, skipped: [] }, /^The leases were not moved: the hook is gone$/ ],
		[ { result: true, added: 1, skipped: [ { address: "192.0.2.1", reason: "refused" } ], more: 15800 }, /^1 leases of dnsmasq are now leases of Kea\. 192\.0\.2\.1: refused 15800 more are not listed\.$/ ]
	]) {
		const page = harness({ moveDnsmasqLeases: reply });

		await loadPage("view.kea.setup", page.env).handleMoveLeases();
		assert.match(page.last(), expected);
	}
});

test("what was taken back is not told as nothing", async () => {
	for (const [ taken, expected ] of [
		[ [ "dhcp4" ], /^Not everything was taken back: .* \| Taken back before that: kea-dhcp4\./ ],
		[ [], /^Nothing was taken back: what waits has changed meanwhile\. Look at the changes again\.$/ ]
	]) {
		const page = harness({ revertWaiting: { result: false, changed: true, taken } });

		await page.backend.revertWaiting([ FILE ]);
		assert.match(text(page), expected);
	}
});

test("who may only read is told when nobody says what waits", async () => {
	const page = harness({ getWaitingRaw: DENIED, getWaiting: TIMEOUT });

	await loadPage("kea.waiting", page.env).open();
	assert.match(page.last(), /gave no answer in time/);
});

test("who may not see the details of a pair gets what everybody may see", async () => {
	const page = harness({ getPairDetails: DENIED, getPair: { me: "a" } });

	assert.deepEqual(await page.backend.getPair(), { me: "a" });
	assert.deepEqual(await page.backend.askPair(), { me: "a" });
});

test("a call that this user may not do is not told as one without an answer", async () => {
	const page = servicesPage({ setService: DENIED, setConflictAction: DENIED, setInitAction: DENIED, moveDnsmasqLeases: DENIED,
		reserveLease: DENIED, getServices: { dhcp4: ON, dhcp6: ON } }, { dhcp4: ON, dhcp6: ON });

	await page.view.handleConflictAction("dnsmasq", "restart");
	await page.view.handleInitAction("stop");
	await page.view.savePendingServices(false);
	await loadPage("view.kea.setup", page.env).handleMoveLeases();
	await page.backend.reserveLease("dhcp4", "00:00:5e:00:53:01", "192.0.2.10", "");
	assert.equal(page.told.length, 5);

	for (const { text } of page.told) {
		assert.match(text, /no permission/);
		assert.doesNotMatch(text, /no answer|may still/);
	}
});

test("after a call that changes something nobody says that nothing was applied", async () => {
	const page = harness({ setupFromDnsmasq: TIMEOUT, moveDnsmasqLeases: TIMEOUT, setPair: TIMEOUT });

	for (const reply of [ await page.backend.setPair("start", null), await page.backend.setupFromDnsmasq(false, {}),
		await page.backend.moveDnsmasqLeases() ])
		assert.match(String(reply.error), /may still carry this out/);
});

test("a reservation without an answer may have been made", async () => {
	const reserve = (page) => page.backend.reserveLease("dhcp4", "00:00:5e:00:53:01", "192.0.2.10", "");
	let page = harness({ reserveLease: TIMEOUT, refresh: [ FILE ] });

	assert.equal(await reserve(page), false);
	assert.match(page.last(), /^kea-dhcp4: The router gave no answer in time.*may still carry this out/);
	assert.doesNotMatch(page.last(), /not reserved/);
	assert.equal(page.count("refresh"), 1);

	page = harness({ reserveLease: { result: false, error: "in use" } });
	assert.equal(await reserve(page), false);
	assert.match(page.last(), /the address was not reserved: in use/);

	page = harness({ reserveLease: { result: true }, getServices: { dhcp4: ON }, getWaitingRaw: [ FILE ], setInitAction: { result: true } });
	assert.equal(await reserve(page), true);
	assert.match(page.last(), /saved and applied/);
});

test("the note at the top is asked for again after a question without an answer", async () => {
	const page = harness({ getServices: TIMEOUT, refresh: [ FILE ] });

	await page.backend.applyConfigs([ "dhcp4" ], {});
	assert.equal(page.count("refresh"), 1);
});

test("the list of what waits is there without an answer, too", async () => {
	const found = await harness({ getWaitingRaw: TIMEOUT }).backend.getWaiting();

	assert.deepEqual([ found.items, found.full ], [ [], false ]);
	assert.match(String(found.error), /nothing was applied/);
});

test("without an answer nobody says that nothing waits", async () => {
	const page = harness({ getServices: TIMEOUT, getWaitingRaw: [], getPairDetails: {} });

	assert.equal(await page.backend.applyWaiting(), false);
	assert.match(page.last(), /gave no answer in time/);
});

test("the switches that wait are applied, and told by what they are", async () => {
	const OFF = { enabled: false, running: false };
	const ENDING = { enabled: false, running: true };
	const run = async (items, before, after, shown) => {
		const page = harness({
			getServices: () => (page.actions.length ? after : before), getPairDetails: {}, getWaitingRaw: items,
			setInitAction: (action) => ({ result: page.actions.push(action) > 0 })
		});

		page.actions = [];

		return [ await page.backend.applyWaiting(shown), page.told.map((one) => one.text).join(" | "), page.actions ];
	};
	const on = { name: "dhcp6", kind: "on" }, off = { name: "dhcp6", kind: "off" };

	let [ done, said, actions ] = await run([ on ], { dhcp4: ON, dhcp6: IDLE }, { dhcp4: ON, dhcp6: ON });

	assert.deepEqual([ done, actions ], [ true, [ "reload" ] ]);
	assert.match(said, /^kea-dhcp6: configuration saved and applied/);

	/* One that is switched off is to stop. */
	[ done, said, actions ] = await run([ off ], { dhcp4: ON, dhcp6: ENDING }, { dhcp4: ON, dhcp6: OFF });
	assert.deepEqual([ done, actions ], [ true, [ "reload" ] ]);
	assert.match(said, /^Kea: configuration saved and applied/);

	/* That is no failure either when its file waits as well. */
	const file6 = { name: "dhcp6", kind: "file" };

	[ done, said ] = await run([ file6, off ], { dhcp4: ON, dhcp6: ENDING }, { dhcp4: ON, dhcp6: OFF });
	assert.equal(done, true);
	assert.match(said, /^kea-dhcp6: configuration saved\. The daemon is switched off and does not run any more\.$/);
	[ done, said ] = await run([ FILE, file6, off ], { dhcp4: ON, dhcp6: ENDING }, { dhcp4: ON, dhcp6: OFF });
	assert.equal(done, true);
	assert.match(said, /kea-dhcp6: .*switched off.* \| kea-dhcp4: configuration saved and applied/);
	[ done, said ] = await run([ FILE, file6, off ], { dhcp4: ON, dhcp6: ENDING }, { dhcp4: IDLE, dhcp6: OFF });
	assert.equal(done, false);
	assert.match(said, /\| kea-dhcp4: the service is not running after the reload/);

	/* A reload would start a Kea that was stopped, maybe while the user looked at the list. */
	for (const items of [ [ off ], [ on ], [ FILE, on ] ]) {
		[ done, said, actions ] = await run([], { dhcp4: IDLE }, { dhcp4: ON }, items);
		assert.deepEqual([ done, actions ], [ false, [] ]);
		assert.match(said, /^There are no changes to apply to a running service\. kea-dhcp4 is switched on/);
	}

	/* What nobody can tell is for the backend to see to. */
	[ done, said, actions ] = await run([ { ...FILE, was: "a", now: "a", unsure: true } ], { dhcp4: ON }, { dhcp4: ON });
	assert.deepEqual([ done, actions ], [ true, [ "reload" ] ]);
});

test("a daemon that nobody asked for is told when the reload ends it, and once", async () => {
	for (const items of [ [ FILE ], [ FILE, { name: "dhcp6", kind: "on" } ] ]) {
		let calls = 0;
		const page = harness({
			getServices: () => (calls++ ? { dhcp4: ON, dhcp6: IDLE } : { dhcp4: ON, dhcp6: ON }),
			getWaitingRaw: items, setInitAction: { result: true }
		});

		assert.equal(await page.backend.applyConfigs([ "dhcp4" ], {}), false);
		assert.match(page.last(), /^kea-dhcp6: the service is not running after the reload/);
	}
});

test("the page says at once that the services gave no answer", async () => {
	for (const [ services, expected ] of [ [ TIMEOUT, true ], [ { dhcp4: ON }, false ] ]) {
		const page = servicesPage({ getServices: services }, null);
		const shown = textOf(page.view.render(await page.view.load()));

		assert.equal(/What is shown here of the services may not be so/.test(shown), expected);
		assert.equal(page.view.answered, !expected);
	}
});

test("the box of a pair stays as it was when the router gives no answer", async () => {
	const pair = { ...loadPage("kea.pair", {}) };
	let state = { me: "a", level: "bad" };
	const page = harness({ getPairDetails: () => (state ? state : TIMEOUT()) });

	pair.describe = (given) => ({ kind: given.level || "none", title: "T", lines: [], replaced: [] });

	const box = loadPage("kea.pairbox", { ...page.env, pair, widgets: { notice: (kind) => "BOX " + kind } });
	let shown = [ "nothing yet" ];
	let look;

	page.env.poll.add = (fn) => (look = fn);
	await box.mount({ replaceChildren: (...nodes) => (shown = nodes), querySelectorAll: () => [] }, false);
	assert.match(String(shown), /^BOX danger/);
	state = null;
	await look();
	assert.match(String(shown), /^BOX danger/);
	state = { me: "a" };
	await look();
	assert.deepEqual(shown, []);
});

test("the dialog says when nobody can tell what Kea runs with", async () => {
	const show = async (item) => {
		const page = harness({ getWaitingRaw: [ { ...FILE, path: "/etc/kea/kea-dhcp4.conf", ...item } ] });

		await loadPage("kea.waiting", page.env).open();

		return page.events[0];
	};
	const sure = await show({ was: "a\n", now: "b\n", unsure: false });
	const other = await show({ was: "a\n", now: "b\n", unsure: true });
	const same = await show({ was: "a\n", now: "a\n", unsure: true });

	assert.match(sure, /CHANGES [1-9].*Revert/);
	assert.doesNotMatch(sure, /Nobody can tell/);
	assert.match(other, /Nobody can tell what Kea runs with.*CHANGES [1-9]/);
	assert.doesNotMatch(other, /Revert|again as it was/);
	assert.match(same, /again as it was before it was changed.*Nobody can tell/);
	assert.doesNotMatch(same, /CHANGES|Revert/);
	assert.match(same, /Save & Apply/);
});

test("a dry run without an answer is none, and the leases are told as not answered for", async () => {
	const page = harness({ setupFromDnsmasq: TIMEOUT, moveDnsmasqLeases: TIMEOUT, setPair: TIMEOUT, getPairDetails: TIMEOUT });

	assert.equal(await page.backend.setupFromDnsmasq(true, {}), null);
	assert.equal((await page.backend.setupFromDnsmasq(false, {})).unanswered, true);
	assert.equal((await page.backend.moveDnsmasqLeases()).unanswered, true);
	assert.equal((await page.backend.setPair("start", null)).unanswered, true);
	/* The box asks again in a moment. */
	assert.deepEqual(await page.backend.getPair(), {});

	const view = loadPage("view.kea.setup", page.env);

	await view.handleMoveLeases();
	assert.match(page.last(), /gave no answer in time/);
});

/* What the page did and said for Save & Apply of what waits */
async function applied(items, before, after, pair) {
	let calls = 0;
	const actions = [];
	const page = harness({
		getServices: () => (calls++ < 2 ? before : after), getPairDetails: pair || {}, getWaitingRaw: items, getConfigRaw: {},
		setInitAction: (action) => ({ result: actions.push(action) > 0 }), refresh: []
	});
	const done = await page.backend.applyWaiting();

	return { page, done, actions, said: page.told.map((one) => one.text) };
}

test("one that is switched off and goes on is not told as one that ended", async () => {
	const file6 = { name: "dhcp6", kind: "file" };
	const off = { name: "dhcp6", kind: "off" };
	const ending = { enabled: false, running: true };
	const found = await applied([ file6, off ], { dhcp4: ON, dhcp6: ending }, { dhcp4: ON, dhcp6: ending });

	assert.doesNotMatch(found.said.join(" | "), /does not run any more/);
});

test("one that did not come up again is not told as one that is switched off", async () => {
	for (const items of [ [ FILE ], [ FILE, { name: "dhcp6", kind: "on" } ] ]) {
		const found = await applied(items, { dhcp4: ON, dhcp6: IDLE }, { dhcp4: IDLE, dhcp6: ON });

		assert.equal(found.done, false);
		assert.deepEqual(found.said, [ "kea-dhcp4: the service is not running after the reload. Check the system log." ]);
	}
});

test("the note at the top goes when nothing waits any more", async () => {
	const found = await applied([ FILE ], { dhcp4: IDLE }, { dhcp4: IDLE });

	assert.deepEqual([ found.done, found.actions, found.page.count("refresh") ], [ false, [], 1 ]);
});

test("what the service of a pair knows of this node is applied, and of the other one not", async () => {
	const problem = (node, item, code) => ({ me: "a", problems: [ { node, item, code } ] });
	const both = { dhcp4: ON, dhcp6: ON };

	for (const [ items, pair, actions, said ] of [
		[ [], problem("a", "dhcp4", "not-applied"), [ "reload" ], /^kea-dhcp4: configuration saved and applied/ ],
		[ [ FILE ], problem("a", "dhcp4", "not-applied"), [ "reload" ], /^kea-dhcp4: configuration saved and applied/ ],
		[ [], problem("a", "services", "not-applied"), [ "reload" ], /^Kea: configuration saved and applied/ ],
		[ [], problem("b", "dhcp4", "not-applied"), [], /^There are no changes/ ],
		[ [], problem("a", "dhcp4", "invalid"), [], /^There are no changes/ ]
	]) {
		const found = await applied(items, both, both, pair);

		assert.deepEqual(found.actions, actions);
		assert.match(found.said.join(" | "), said);
	}
});

test("what a daemon says of itself is shown as it is now", async () => {
	const deaf = { dhcp4: { reachable: true, sockets: { status: "failed" } } };
	const fine = { dhcp4: { reachable: true, sockets: { status: "ready" } } };
	const page = servicesPage({ getServices: { dhcp4: ON }, getDaemonState: fine }, { dhcp4: ON });

	page.view.daemons = deaf;
	await page.view.refresh();
	assert.deepEqual(page.view.daemons, fine);
});

test("each switch is saved as the user set it", async () => {
	const saved = {};
	const page = servicesPage({ getServices: { dhcp4: ON }, setService: (name, enabled) => {
		saved[name] = enabled;

		return true;
	} }, { dhcp4: ON });

	page.view.pendingServices = { dhcp4: true, dhcp6: false };
	await page.view.savePendingServices(true);
	assert.deepEqual(saved, { dhcp4: true, dhcp6: false });
});

test("Setup does not say that kea-dhcp4 is stopped when nobody told it", async () => {
	for (const [ services, says ] of [ [ TIMEOUT, false ], [ { dhcp4: IDLE }, true ], [ { dhcp4: ON }, false ] ]) {
		const page = harness({ setupFromDnsmasq: {}, getStatus: {}, nodes: {}, getServices: services });
		const view = loadPage("view.kea.setup", page.env);

		assert.equal(/kea-dhcp4 is not running/.test(textOf(view.render(await view.load()))), says);
	}
});

test("a button of the pair that got no answer is not told as refused", async () => {
	for (const [ reply, expected ] of [ [ TIMEOUT, /^The router gave no answer in time.*may still carry this out/ ], [ { result: false }, /^refused$/ ] ]) {
		const page = harness({ getPairDetails: { me: "a" }, setPair: reply });
		const pair = { describe: () => ({ kind: "bad", title: "T", lines: [], replaced: [], canRetry: true }), refusal: () => "refused" };
		let press;
		const box = loadPage("kea.pairbox", { ...page.env, pair, widgets: { notice: (kind, nodes) => ({ kind, children: nodes }) } });

		box.render = (state, said, always, act) => {
			press = act;

			return [];
		};
		await box.mount({ replaceChildren: () => {}, querySelectorAll: () => [] }, false);
		await press("retry");
		assert.match(page.last(), expected);
	}
});

test("who may not ask is told so", async () => {
	const page = harness({ getServices: DENIED, getWaitingRaw: [ FILE ], getPairDetails: {} });

	assert.equal(await page.backend.applyWaiting(), false);
	assert.match(page.last(), /no permission/);
});

test("with one file of several unsure there is no way back", async () => {
	const file = { ...FILE, path: "/etc/kea/kea-dhcp4.conf", was: "a\n", now: "b\n" };
	const page = harness({ getWaitingRaw: [ { ...file, unsure: true }, { ...file, name: "dhcp6", unsure: false } ] });

	await loadPage("kea.waiting", page.env).open();
	assert.doesNotMatch(page.events[0], /Revert/);
});

test("a file that the router did not send is told, and is none that is empty", async () => {
	const file = { result: true, content: "{}", revision: "1" };
	const none = { result: false, error: "config file does not exist" };

	for (const [ raw, masked, expected ] of [
		[ file, null, file ], [ none, null, none ], [ DENIED, { ...file, masked: 1 }, { ...file, masked: 1 } ]
	]) {
		const page = harness({ getConfigRaw: raw, getConfig: masked });

		assert.deepEqual(await page.backend.getConfig("dhcp4"), expected);
		assert.equal(page.count("getConfig"), masked ? 1 : 0);
	}

	for (const handlers of [ { getConfigRaw: TIMEOUT, getConfig: file }, { getConfigRaw: STATUS, getConfig: file }, { getConfigRaw: DENIED, getConfig: TIMEOUT }, { getConfigRaw: DENIED, getConfig: STATUS } ]) {
		const found = await harness(handlers).backend.getConfig("dhcp4");

		assert.deepEqual([ found.result, found.unanswered, found.content ], [ false, true, undefined ]);
		assert.match(found.error, /^The router gave no answer in time .*so the file is not shown/);
	}
});

test("a save says when there was no file to make it from", async () => {
	for (const [ revision, sent ] of [ [ "1:2:3", "1:2:3" ], [ undefined, "none" ] ]) {
		let base;
		const page = harness({ saveConfig: (name, content, from) => {
			base = from;

			return { result: true };
		} });

		await page.backend.saveConfig("dhcp4", "{}", revision);
		assert.equal(base, sent);
	}
});

test("a file that is too large to be sent is not sent, and the user is told so", async () => {
	/* Counted in bytes, and as it is sent: each line break and quote takes two. */
	for (const [ content, sent ] of [ [ "x".repeat(63900), true ], [ "x".repeat(64000), false ], [ "\n".repeat(33000), false ], [ "\u00e9".repeat(33000), false ] ]) {
		const page = harness({ saveConfig: { result: true } });
		const saved = await page.backend.saveConfig("dhcp4", content, "1");

		assert.deepEqual([ page.count("saveConfig"), !!saved ], [ sent ? 1 : 0, sent ]);

		if (!sent)
			assert.match(page.last(), /^kea-dhcp4: nothing was saved\. The file is too large to be sent/);
	}
});

test("Kea is started again for a daemon that a reload leaves alone", async () => {
	/* What the router says to the reload and to the restart, and the user when asked */
	for (const [ reload, restart, yes, sent, done ] of [
		[ {}, null, true, [ "reload false" ], true ],
		[ { left: [ "dhcp4" ] }, {}, true, [ "reload false", "restart false" ], true ],
		[ { left: [ "dhcp6" ] }, {}, true, [ "reload false", "restart false" ], true ],
		[ { left: [ "dhcp4" ] }, { reason: "partner-away" }, true, [ "reload false", "restart false", "restart true" ], true ],
		[ { left: [ "dhcp4" ] }, { reason: "partner-away" }, false, [ "reload false", "restart false" ], false ],
		[ { left: [ "dhcp6" ] }, { reason: "partner-away" }, false, [ "reload false", "restart false" ], false ],
		[ { left: [ "dhcp4" ] }, TIMEOUT, true, [ "reload false", "restart false" ], false ],
		[ { left: [ "dhcp4" ] }, { result: false }, true, [ "reload false", "restart false" ], false ],
		[ { left: [ "dhcp6" ] }, { result: false }, true, [ "reload false", "restart false" ], false ]
	]) {
		const calls = [];
		const page = harness({ ask: () => yes, getServices: { dhcp4: ON, dhcp6: ON }, getWaitingRaw: [ FILE ], setInitAction: (action, anyway) => {
			calls.push(`${action} ${anyway}`);

			if (action === "restart" && restart === TIMEOUT)
				return TIMEOUT();

			const said = action === "reload" ? reload : restart;

			return said.reason && !anyway ? { result: false, ...said } : { result: true, ...(said.reason ? {} : said) };
		} });

		assert.equal(await page.backend.applyConfigs([ "dhcp4" ], {}), done);
		assert.deepEqual(calls, sent);

		const said = page.told.map((one) => one.text).join(" | ");
		const failed = !done && restart.result === false;
		const left = !done && restart !== TIMEOUT && reload.left[0];

		assert.equal(said.includes(`kea-${left} goes on with the configuration it had: Kea is started again only for another file`), !!left && !failed);
		assert.equal(said.includes(`kea-${left} had to be started again for its configuration, and that failed`), failed);
		assert.equal(/kea-dhcp4: configuration saved and applied/.test(said), restart !== TIMEOUT && left !== "dhcp4");
		assert.equal(/configuration saved and applied/.test(said), restart !== TIMEOUT && left !== "dhcp4");
		assert.doesNotMatch(said, /the reload failed/);
		assert.equal(/no answer/.test(said), restart === TIMEOUT);
	}
});

test("no answer to what the user wants anyway is told", async () => {
	for (const [ reply, said ] of [ [ TIMEOUT, /no answer/ ], [ () => ({ result: true }), /configuration saved and applied/ ] ]) {
		const page = harness({ ask: () => true, getServices: { dhcp4: ON }, getWaitingRaw: [ FILE ],
			setInitAction: (action, anyway) => anyway ? reply() : { result: false, reason: "partner-away" } });

		assert.equal(await page.backend.applyConfigs([ "dhcp4" ], {}), reply !== TIMEOUT);
		assert.match(page.told.map((one) => one.text).join(" | "), said);
	}
});

test("Start tells which daemons go on without their change", async () => {
	for (const [ action, left, calls ] of [ [ "start", [ "dhcp4" ], [ "start" ] ], [ "start", undefined, [ "start" ] ],
	                                        [ "restart", undefined, [ "restart" ] ] ]) {
		const sent = [];
		const page = servicesPage({ getWaitingRaw: [ FILE ], setInitAction: (name) => {
			sent.push(name);

			return { result: true, ...(left ? { left } : {}) };
		} }, { dhcp4: ON });

		page.view.refresh = () => {};
		await page.view.handleInitAction(action);
		assert.deepEqual(sent, calls);

		const said = page.told.map((one) => one.text).join(" | ");

		assert.match(said, /Kea init action completed/);
		assert.equal(/kea-dhcp4 goes on with the configuration it had/.test(said), !!left);
	}
});

test("Reload is not completed for a daemon that goes on without its change", async () => {
	for (const [ again, yes, firewall, said, completed, notes ] of [
		[ { result: false, reason: "partner-away" }, false, undefined, /kea-dhcp4 goes on with the configuration it had/, false, 1 ],
		[ { result: false, reason: "partner-away" }, false, true, /kea-dhcp4 goes on .*ha-cluster was told/, false, 2 ],
		[ { result: false }, true, undefined, /kea-dhcp4 had to be started again for its configuration, and that failed/, false, 1 ],
		[ TIMEOUT, true, undefined, /no answer/, false, 1 ],
		[ { result: true }, true, undefined, /^Kea init action completed\.$/, true, 1 ]
	]) {
		const page = servicesPage({
			ask: () => yes,
			getWaitingRaw: [ FILE ],
			setInitAction: (action) => action === "reload" ? { result: true, left: [ "dhcp4" ], cluster_firewall: firewall } :
				(again === TIMEOUT ? TIMEOUT() : again)
		}, { dhcp4: ON });

		page.view.refresh = () => {};
		await page.view.handleInitAction("reload");

		const told = page.told.map((one) => one.text);

		assert.match(told.join(" | "), said);
		assert.equal(/Kea init action completed/.test(told.join(" | ")), completed);
		assert.equal(told.length, notes, told.join(" | "));
	}
});

test("Start asks as Reload does, since procd starts a daemon again whose file changed", async () => {
	const stops = { ...FILE, warnings: [ { code: "database", value: "mysql", effect: "no-start" } ] };

	for (const action of [ "start", "reload", "restart" ])
		for (const [ waits, reason, yes, calls, asked, done ] of [
			[ [], null, false, [ `${action} false` ], 0, true ],
			[ [ FILE ], null, false, [ `${action} false` ], 0, true ],
			[ [ stops ], null, false, [], 1, false ],
			[ [ stops ], null, true, [ `${action} false` ], 1, true ],
			[ [ FILE ], "partner-away", false, [ `${action} false` ], 1, false ],
			[ [ FILE ], "partner-away", true, [ `${action} false`, `${action} true` ], 1, true ]
		]) {
			const sent = [], titles = [];
			const page = servicesPage({
				ask: (title) => {
					titles.push(title);

					return yes;
				},
				getWaitingRaw: waits,
				setInitAction: (name, anyway) => {
					sent.push(`${name} ${anyway}`);

					return reason && !anyway ? { result: false, reason } : { result: true };
				}
			}, { dhcp4: ON });

			page.view.refresh = () => {};
			await page.view.handleInitAction(action);
			assert.deepEqual([ sent, titles.length ], [ calls, asked ]);
			assert.ok(titles.every((title) => title.toLowerCase() === `${action} kea`));
			assert.equal(/Kea init action completed/.test(page.told.map((one) => one.text).join(" | ")), done);
		}

	/* Nobody is asked before Kea is stopped. */
	const page = servicesPage({ getWaitingRaw: TIMEOUT, setInitAction: { result: true } }, { dhcp4: ON });

	page.view.refresh = () => {};
	await page.view.handleInitAction("stop");
	assert.equal(page.count("setInitAction"), 1);
});

test("Setup tells a user without permission so", async () => {
	for (const [ reply, expected ] of [ [ DENIED, /could not be made: this user has no permission/ ], [ TIMEOUT, /could not be made: no answer/ ] ]) {
		const page = harness({ setupFromDnsmasq: reply, getStatus: {}, nodes: {}, getServices: { dhcp4: ON } });
		const view = loadPage("view.kea.setup", page.env);

		assert.match(textOf(view.render(await view.load())), expected);
	}
});

const text = (page) => page.told.map((one) => one.text).join(" | ");
const STOPS = { ...FILE, warnings: [ { code: "database", value: "mysql", effect: "no-start" } ] };
const NO_ANSWER = /The router gave no answer in time/;

/* E() for a test that clicks, or that looks at what a page puts into a node later */
function live(tag, attributes, children) {
	const bare = Array.isArray(attributes) || typeof attributes !== "object" || attributes === null || attributes instanceof String ||
		"children" in attributes;
	const node = {
		tag, attributes: bare ? {} : attributes, children: bare ? attributes : children,
		replaceChildren: (...nodes) => (node.children = nodes)
	};

	return node;
}

/*
 * The real dialogs in a browser as far as they need one: LuCI has one dialog for all
 * that is shown, and tells nobody when that changes.
 */
function withDialogs(page) {
	const watching = new Set();
	const changed = () => watching.forEach((one) => queueMicrotask(() => watching.has(one) && one.fn()));
	const modal = { nodes: [], open: false, contains: (node) => modal.nodes.includes(node) };
	const found = (node, name) => Array.isArray(node) ? node.flatMap((one) => found(one, name)) :
		!node || typeof node !== "object" || !("children" in node) ? [] :
			(node.tag === "button" && textOf(node.children) === name ? [ node ] : found(node.children, name));

	page.env.E = live;
	page.env.ui.showModal = (title, nodes) => {
		Object.assign(modal, { title: String(title), nodes, open: true });
		changed();

		return modal;
	};
	page.env.ui.hideModal = () => {
		modal.open = false;
		changed();
	};
	page.env.document.body = { classList: { contains: () => modal.open } };
	page.env.MutationObserver = function(fn) {
		this.fn = fn;
		this.observe = () => watching.add(this);
		this.disconnect = () => watching.delete(this);
	};
	page.env.dialogs = loadPage("kea.dialogs", page.env);
	page.env.backend = page.backend = loadPage("kea.backend", page.env);

	return Object.assign(modal, {
		says: () => textOf(modal.nodes),
		press: (name) => found(modal.nodes, name)[0].attributes.click(),
		watched: () => watching.size
	});
}

const turns = async (count) => {
	for (let i = 0; i < count; i++)
		await new Promise((resolve) => setImmediate(resolve));
};

test("a question that another dialog replaces or hides is answered with no", async () => {
	for (const [ end, expected ] of [
		[ (modal) => modal.press("Cancel"), false ],
		[ (modal) => modal.press("Yes"), true ],
		[ (modal, ui) => ui.hideModal(), false ],
		[ (modal, ui) => ui.showModal("Session expired", [ "of LuCI" ]), false ],
		[ (modal, ui, dialogs) => dialogs.confirm("Another one", "", "Do it", () => {}), false ]
	]) {
		const page = harness({});
		const modal = withDialogs(page);
		const { ui, dialogs } = page.env;
		let answer = "none yet";

		assert.equal(dialogs.isAsking(), false);
		dialogs.ask("Reload Kea", "Really?", "Yes").then((value) => (answer = value));
		await turns(2);
		assert.deepEqual([ answer, dialogs.isAsking(), modal.says() ], [ "none yet", true, "Really? Cancel   Yes" ]);

		end(modal, ui, dialogs);
		await turns(1);
		assert.deepEqual([ answer, dialogs.isAsking(), modal.watched() ], [ expected, false, 0 ]);
		/* The dialog that came instead stays. */
		assert.equal(modal.open, modal.title !== "Reload Kea");
	}

	/* One question after the other: the first one ends, and the second one waits. */
	const page = harness({});
	const modal = withDialogs(page);
	const answers = [];

	page.env.dialogs.ask("First", "1", "Yes").then((value) => answers.push([ 1, value ]));
	page.env.dialogs.ask("Second", "2", "Yes").then((value) => answers.push([ 2, value ]));
	await turns(2);
	assert.deepEqual([ answers, page.env.dialogs.isAsking(), modal.title ], [ [ [ 1, false ] ], true, "Second" ]);
	modal.press("Yes");
	await turns(1);
	assert.deepEqual([ answers, page.env.dialogs.isAsking(), modal.open ], [ [ [ 1, false ], [ 2, true ] ], false, false ]);
});

test("the page is not held for ever by a question that is gone", async () => {
	const node = { inert: false, style: {}, setAttribute: () => {}, removeAttribute: () => {}, contains: () => false };
	const page = harness({ page: node, getServices: { dhcp4: ON }, getWaitingRaw: [ FILE ],
		setInitAction: (action, anyway) => anyway ? { result: true } : { result: false, reason: "partner-away" } });
	const modal = withDialogs(page);
	const view = {};
	const saved = page.backend.saveOnce(view, true, () => page.backend.applyConfigs([ "dhcp4" ], {}));

	await turns(5);
	assert.deepEqual([ node.inert, modal.title, page.env.dialogs.isAsking() ], [ true, "Reload Kea", true ]);

	/* The list of what waits, asked for before: it leaves the question there. */
	await loadPage("kea.waiting", page.env).open();
	assert.deepEqual([ modal.title, modal.open, node.inert ], [ "Reload Kea", true, true ]);
	page.env.ui.showModal("Session expired", []);
	assert.equal(await saved, false);
	await turns(1);
	assert.deepEqual([ node.inert, view.keaSaving, page.count("setInitAction") ], [ false, null, 1 ]);
	assert.match(text(page), /^kea-dhcp4: configuration saved, not applied\./);

	/* Nothing waits: that hides no question either. */
	const other = harness({ getWaitingRaw: [] });
	const dialog = withDialogs(other);

	other.env.dialogs.ask("Move reservation", "?", "Move");
	await loadPage("kea.waiting", other.env).open();
	assert.equal(dialog.open, true);
	dialog.press("Cancel");
	await loadPage("kea.waiting", other.env).open();
	assert.equal(dialog.open, false);
});

test("the autostart is switched at once, and has nothing to do with a file that waits", async () => {
	for (const action of [ "enable", "disable", "stop" ])
		for (const waits of [ [ STOPS ], TIMEOUT ]) {
			const asked = [], sent = [];
			const page = servicesPage({ ask: (title) => asked.push(title) > 0, getWaitingRaw: waits, setInitAction: (name) => {
				sent.push(name);

				return { result: true };
			} }, { dhcp4: ON });

			page.view.refresh = () => Promise.resolve();
			await page.view.handleInitAction(action);
			assert.deepEqual([ sent, asked, text(page) ], [ [ action ], [], "Kea init action completed." ]);
		}

	const page = servicesPage({ setInitAction: TIMEOUT }, { dhcp4: ON });

	await page.view.handleInitAction("disable");
	assert.match(text(page), /gave no answer in time.*may still carry this out/);
});

test("a daemon that is switched off is not told to run", async () => {
	const page = harness({ getWaitingRaw: [ { name: "dhcp6", kind: "off" } ] });

	await loadPage("kea.waiting", page.env).open();
	assert.match(page.events[0], /kea-dhcp6 is switched off, and that is not applied yet\./);
	assert.doesNotMatch(page.events[0], /still runs\./);
});

test("the page takes no input while the example entries are removed", async () => {
	const node = { inert: false, style: {}, setAttribute: () => {}, removeAttribute: () => {}, contains: () => false };
	const sent = [];
	let done;
	const page = harness({ page: node, getServices: { dhcp4: ON }, saveConfig: (name, content) => {
		sent.push(content);

		return new Promise((resolve) => (done = resolve));
	} });
	let removed;

	page.env.dialogs.confirm = (title, message, label, action) => (removed = action());

	const view = loadPage("kea.editor", { ...page.env, widgets: {}, hatab: {} }).createView("dhcp4").prototype;

	Object.assign(view, { config: { Dhcp4: {} }, buildConfig: () => ({ Dhcp4: { "valid-lifetime": 4000 } }), reload: () => Promise.resolve() });
	view.removeSamples();
	await turns(1);
	assert.deepEqual([ node.inert, sent.length ], [ true, 1 ]);

	/* A Save meanwhile is the same click. */
	view.save(false);
	await turns(1);
	assert.equal(sent.length, 1);
	done({ result: true });
	await removed;
	await turns(1);
	assert.equal(node.inert, false);

	/* What the form does not take is told by it, and nothing is saved. */
	view.buildConfig = () => null;
	view.removeSamples();
	await removed;
	await turns(1);
	assert.deepEqual([ sent.length, node.inert ], [ 1, false ]);
});

test("after a no the page says of a switch what is so", async () => {
	const NOW = /The daemon runs with its previous configuration/;
	const on = { name: "dhcp6", kind: "on" }, off = { name: "dhcp6", kind: "off" };
	const file6 = { name: "dhcp6", kind: "file" };

	for (const [ items, expected, switches ] of [
		[ [ FILE ], /^kea-dhcp4: configuration saved, not applied\. The daemon runs/, false ],
		[ [ on ], null, true ],
		[ [ off ], null, true ],
		[ [ FILE, on ], /^kea-dhcp4: configuration saved, not applied\. The daemon runs/, true ],
		[ [ FILE, off ], /^kea-dhcp4: configuration saved, not applied\. The daemon runs/, true ],
		[ [ FILE, file6 ], /^kea-dhcp4, kea-dhcp6: configuration saved, not applied\. The daemon runs/, false ]
	]) {
		const page = harness({
			ask: () => false, getServices: { dhcp4: ON, dhcp6: { enabled: items.includes(on), running: !items.includes(on) } },
			getPairDetails: {}, getWaitingRaw: items, setInitAction: { result: false, reason: "partner-away" }
		});

		assert.equal(await page.backend.applyWaiting(), false);

		if (expected)
			assert.match(text(page), expected);
		else
			assert.doesNotMatch(text(page), NOW);

		assert.equal(/Kea service settings saved, not applied yet/.test(text(page)), switches);
		assert.equal(page.told.length, (expected ? 1 : 0) + (switches ? 1 : 0));
	}
});

test("Services does not guess what the router did not tell", async () => {
	const status = { init_installed: true, init_enabled: true, conflicts: { dnsmasq: { installed: true, enabled: true, running: true } },
		binaries: { dhcp4: { installed: true } }, configs: { dhcp4: { exists: true } } };
	const services = { dhcp4: { ...ON, section: "dhcp4" } };
	const guess = /Missing|Stopped|Disabled|Unavailable|Not configured/;

	for (const [ first, second, kea, components ] of [
		[ TIMEOUT, services, /unknown.*Running/, /unknown.*unknown.*Enabled.*Running/ ],
		[ STATUS, services, /unknown.*Running/, /unknown.*unknown.*Enabled.*Running/ ],
		[ status, TIMEOUT, /Installed.*Enabled.*unknown/, /Installed.*Present.*unknown.*unknown/ ],
		[ TIMEOUT, TIMEOUT, /unknown.*unknown.*unknown.*unknown/, /unknown.*unknown.*unknown.*unknown/ ]
	]) {
		const page = servicesPage({ getStatus: first, getServices: second }, null);

		page.view.render(await page.view.load());

		const init = textOf(page.view.renderInitSection());
		const parts = textOf(page.view.renderServiceSection());

		assert.match(init, /What is shown here of the services may not be so/);
		assert.match(init.split("/etc/init.d/kea")[1], kea);
		assert.match(parts.split("UCI section")[1].split("DHCPv6 server")[0], components);
		assert.doesNotMatch(init, guess);
		assert.doesNotMatch(parts.split("DHCPv6 server")[0], guess);

		if (first !== status)
			assert.doesNotMatch(textOf(page.view.renderConflictSection()), guess);
	}

	/* What the router did tell, it did. */
	const page = servicesPage({ getStatus: {}, getServices: {} }, null);

	page.view.render(await page.view.load());
	assert.match(textOf(page.view.renderInitSection()), /Missing.*Disabled.*Stopped.*Unavailable/);
	assert.match(textOf(page.view.renderServiceSection()), /Missing.*Missing.*Not configured.*Stopped/);
});

test("Configuration, Leases and Import say when no answer came, and no more than that", async () => {
	const FACTS = /No Kea config files were found|No lease file yet|No leases are in use|DHCPv4 \(0\)|No static leases were found/;

	for (const failing of [ TIMEOUT, STATUS, {} ]) {
		const page = harness({ getConfigList: failing, getLeases: failing, importDnsmasqDryRun: failing });
		const silent = typeof failing !== "object";

		page.env.E = live;

		const list = loadPage("view.kea.configuration", page.env);

		list.render(await list.load());

		const leases = loadPage("view.kea.leases", page.env);

		leases.render(await leases.load());

		const statics = loadPage("view.kea.import-dnsmasq", page.env);

		statics.render(await statics.load());

		const shown = [ list.editorNode, leases.node, statics.tableNode ].map(textOf);

		for (const one of shown) {
			assert.equal(NO_ANSWER.test(one), silent, one);
			assert.equal(FACTS.test(one), !silent, one);
		}
	}
});

test("the list of the leases stays when the router does not answer once", async () => {
	const lease = { address: "192.0.2.10", state: "active", expires: 100, subnet_id: 1 };
	let now = { time: 1, dhcp4: { exists: true, count: 1, items: [ lease ] }, dhcp6: { exists: true } };
	const page = harness({ getLeases: () => (now === TIMEOUT ? TIMEOUT() : now) });
	let look, shown;

	page.env.poll.add = (fn) => (look = fn);

	const view = loadPage("view.kea.leases", page.env);

	view.draw = (leases) => (shown = leases);
	view.render(await view.load());
	assert.equal(shown, now);
	now = TIMEOUT;
	await look();
	assert.equal(shown.dhcp4.items.length, 1);
	now = { time: 2, dhcp4: { exists: true, items: [] } };
	await look();
	assert.equal(shown, now);
});

test("Overview does not say No for what the router did not tell", async () => {
	for (const [ status, leases, expected, wrong ] of [
		[ TIMEOUT, TIMEOUT, NO_ANSWER, /\bNo\b|\bYes\b|Kea keeps no leases yet|In use: 0/ ],
		[ {}, {}, /\bNo\b.*Kea keeps no leases yet/, NO_ANSWER ]
	]) {
		const page = harness({ getStatus: status, getLeases: leases, getDaemonState: {}, validate: {}, getLog: {} });

		page.env.network = { getHostHints: () => Promise.resolve(null) };
		page.env.leasetable = { countActive: () => 0, render: () => null };
		page.env.E = live;

		const view = loadPage("view.kea.overview", page.env);
		const shown = textOf(view.render(await view.load()));

		assert.match(shown, expected);
		assert.doesNotMatch(shown, wrong);

		if (status === TIMEOUT)
			assert.match(shown, /kea-dhcp4 unknown.*kea-dhcp4\.conf unknown/);
	}
});

test("the forms do not say that a package is missing when nobody told them", async () => {
	for (const [ status, claims ] of [ [ TIMEOUT, false ], [ { hooks: {} }, true ] ]) {
		const page = harness({ getStatus: status, getConfigRaw: {}, getNetworkInterfaces: {}, nodes: {} });
		const widgets = { field: (label, node, says) => String(says), checkbox: () => "" };
		let hooks;
		const hatab = { render: (family, state, given) => {
			hooks = given;

			return [];
		} };
		const view = loadPage("kea.editor", { ...page.env, widgets, hatab }).createView("dhcp4").prototype;
		const data = await view.load();

		view.status = data[2] || {};
		view.editorNode = { replaceChildren: () => {} };
		assert.equal(/is not installed/.test(view.renderDnsNames({ dnsNamesState: { state: "on" } })), claims);
		view.renderHa();
		assert.deepEqual([ !hooks.ha, !hooks.lease_cmds ], [ claims, claims ]);
	}

	/* Setup would make a file without the pair of a cluster that nobody told it of. */
	const page = harness({ getStatus: TIMEOUT, nodes: {}, getServices: { dhcp4: ON }, setupFromDnsmasq: { result: true, reason: "dry-run", check: { valid: true } } });
	const view = loadPage("view.kea.setup", page.env);
	const shown = textOf(view.render(await view.load()));

	assert.match(shown, /could not be made: no answer/);
	assert.doesNotMatch(shown, /names no pair|Write the configuration/);
});

test("Services names a daemon that ended at once, and does not say completed then", async () => {
	for (const [ action, left, firewall, expected ] of [
		[ "restart", undefined, undefined, /^kea-dhcp6: the service is not running after the start\. Check the system log\.$/ ],
		[ "start", undefined, undefined, /^kea-dhcp6: the service is not running after the start\. Check the system log\.$/ ],
		[ "reload", undefined, undefined, /^kea-dhcp6: the service is not running after the reload\. Check the system log\.$/ ],
		[ "start", [ "dhcp4" ], undefined, /^kea-dhcp6: the service is not running.* \| kea-dhcp4 goes on with the configuration it had/ ],
		[ "restart", undefined, true, /^kea-dhcp6: the service is not running.* \| ha-cluster was told/ ]
	]) {
		/* It is there still right after the action. */
		let running = true;
		const page = servicesPage({
			getServices: () => ({ dhcp4: ON, dhcp6: { enabled: true, running }, dhcp_ddns: { enabled: false, running: false } }),
			getWaitingRaw: [], setInitAction: () => ({ result: true, cluster_firewall: firewall, ...(left ? { left } : {}) })
		}, { dhcp4: ON });

		page.env.window.setTimeout = (fn, ms) => {
			assert.ok(ms >= 2000);
			running = false;
			setImmediate(fn);
		};
		await page.view.handleInitAction(action);
		assert.match(text(page), expected);
		assert.doesNotMatch(text(page), /completed/);
		assert.equal(page.view.services.dhcp6.running, false, "the table has it as well");
	}

	/* Without an answer nobody knows. */
	let told = false;
	const page = servicesPage({
		getServices: () => (told ? TIMEOUT() : { dhcp4: ON }), getWaitingRaw: [],
		setInitAction: () => {
			told = true;

			return { result: true };
		}
	}, { dhcp4: ON });

	await page.view.handleInitAction("restart");
	assert.match(text(page), /^Kea: Kea was told to read its files\. Whether it runs since is not known/);
	assert.doesNotMatch(text(page), /completed/);
});

test("a switch is applied although the daemon of the file has ended", async () => {
	const ENDING = { enabled: false, running: true }, OFF = { enabled: false, running: false };
	const off = { name: "dhcp6", kind: "off" };
	let found = await applied([ FILE, off ], { dhcp4: IDLE, dhcp6: ENDING, ctrl_agent: ON }, { dhcp4: IDLE, dhcp6: OFF, ctrl_agent: ON });

	assert.deepEqual([ found.done, found.actions ], [ true, [ "reload" ] ]);
	assert.match(found.said.join(" | "), /^kea-dhcp4: configuration saved\. The service is not running; .* \| Kea: configuration saved and applied/);

	/* Not when it was the file alone, */
	found = await applied([ FILE ], { dhcp4: IDLE, ctrl_agent: ON }, { dhcp4: IDLE, ctrl_agent: ON });
	assert.deepEqual([ found.done, found.actions, found.said.length ], [ false, [], 1 ]);

	/* and not when all of Kea was stopped after the first look: a reload would start it. */
	for (const items of [ [ FILE, off ], [ off ], [ { name: "dhcp6", kind: "on" } ] ]) {
		let calls = 0;
		const page = harness({ getServices: () => (calls++ ? { dhcp4: IDLE, dhcp6: OFF } : { dhcp4: ON, dhcp6: ENDING }),
			getPairDetails: {}, getWaitingRaw: items, setInitAction: { result: true } });

		assert.equal(await page.backend.applyWaiting(), false);
		assert.equal(page.count("setInitAction"), 0);
		assert.equal(page.told.length, 1);
	}
});

test("texts that are too large to compare are told as that", async () => {
	const page = harness({});
	const lines = [ { op: "@", text: "" }, { op: "+", text: "new" }, { op: "@", text: "Too large." } ];
	const shown = textOf(loadPage("kea.dialogs", { ...page.env, MutationObserver: null }).renderChanges(lines));

	assert.equal(shown, "… + new Too large.");

	/* The router leaves them out when they are more than it can send. */
	for (const unsure of [ false, true ]) {
		const other = harness({ getWaitingRaw: [ { ...FILE, path: "/etc/kea/kea-dhcp4.conf", unsure, too_large: true } ] });

		await loadPage("kea.waiting", other.env).open();
		assert.match(other.events[0], /CHANGES 1 The texts are too large to compare line by line\..*Save & Apply/);
		assert.equal(/Revert/.test(other.events[0]), !unsure);
		assert.equal(/Nobody can tell/.test(other.events[0]), unsure);
		assert.doesNotMatch(other.events[0], /again as it was/);
	}
});

test("Save & Apply of the list applies what the list shows, or nothing", async () => {
	const shown = [ { ...FILE, was: "a", now: "b" } ];
	const changed = /^Nothing was applied: what waits has changed meanwhile\. Look at the changes again\.$/;

	for (const [ now, sent, done, expected ] of [
		[ [ { ...FILE, was: "a", now: "b" } ], 1, true, /saved and applied/ ],
		[ [ { ...FILE, revision: "2" } ], 0, null, changed ],
		[ [ { ...FILE, kind: "on" } ], 0, null, changed ],
		[ [ FILE, { name: "dhcp6", kind: "off" } ], 0, null, changed ],
		/* Taken back or applied elsewhere */
		[ [], 0, false, /^There are no changes to save or to apply\.$/ ],
		[ TIMEOUT, 0, false, /no answer in time.*nothing was applied/ ]
	]) {
		const page = harness({ getServices: { dhcp4: ON, dhcp6: ON }, getPairDetails: {}, getWaitingRaw: now, setInitAction: { result: true } });

		assert.equal(await page.backend.applyWaiting(shown), done);
		assert.equal(page.count("setInitAction"), sent);
		assert.match(text(page), expected);
	}

	/* The dialog shows the new list then. */
	let now = shown;
	const page = harness({ getServices: { dhcp4: ON }, getPairDetails: {}, getWaitingRaw: () => now });
	const modal = withDialogs(page);

	await loadPage("kea.waiting", page.env).open();
	now = [ { ...FILE, revision: "2", was: "a", now: "c" } ];
	await modal.press("Save & Apply");
	assert.match(text(page), changed);
	assert.equal(modal.open, true);
	assert.match(modal.says(), /\+ c/);
	assert.doesNotMatch(modal.says(), /\+ b/);
});

test("a Kea that was stopped while the user was asked is not started by a yes", async () => {
	const all = { dhcp4: ON }, none = { dhcp4: IDLE };

	for (const [ waits, reason, left, sent ] of [
		[ [ STOPS ], null, false, [] ],
		[ [ FILE ], "partner-away", false, [ "reload false" ] ],
		[ [ FILE ], null, true, [ "reload false", "restart false" ] ]
	]) {
		const calls = [];
		let services = all;
		const page = harness({
			ask: () => {
				services = none;

				return true;
			},
			getServices: () => services, runs: () => services, getWaitingRaw: waits,
			setInitAction: (action, anyway) => {
				calls.push(`${action} ${anyway}`);

				if (action === "reload" && left)
					return { result: true, left: [ "dhcp4" ] };

				return (reason || left) && !anyway ? { result: false, reason: "partner-away" } : { result: true };
			}
		});

		assert.equal(await page.backend.applyConfigs([ "dhcp4" ], {}), false);
		assert.deepEqual(calls, sent);
		assert.equal(text(page), "kea-dhcp4: configuration saved. The service is not running; start it from the Services page.");
	}

	/* On Services: Start and Restart are to start it, and Save & Apply of a switch is not. */
	for (const [ press, sent, expected ] of [
		[ (view) => view.handleInitAction("start"), [ "start false", "start true" ], /^Kea init action completed/ ],
		[ (view) => view.handleInitAction("restart"), [ "restart false", "restart true" ], /^Kea init action completed/ ],
		[ (view) => view.handleInitAction("reload"), [ "reload false" ], /^The service is not running; start it/ ],
		[ (view) => view.saveAndApply(), [ "restart false" ], /^Kea service settings saved\. Start Kea manually when ready\.$/ ]
	]) {
		const calls = [];
		let services = all;
		const page = servicesPage({
			ask: () => {
				services = none;

				return true;
			},
			getServices: () => services, runs: () => services, getWaitingRaw: [ FILE ], refresh: [ FILE ],
			setInitAction: (action, anyway) => {
				calls.push(`${action} ${anyway}`);

				if (anyway)
					services = all;

				return anyway ? { result: true } : { result: false, reason: "partner-away" };
			}
		}, all);

		await press(page.view);
		assert.deepEqual(calls, sent);
		assert.match(text(page), expected);
	}

	/* When nobody answers it is not done. */
	let calls = 0;
	const page = harness({ ask: () => true, getWaitingRaw: [ STOPS ], getServices: () => (calls++ ? TIMEOUT() : all), setInitAction: { result: true } });

	assert.equal(await page.backend.applyConfigs([ "dhcp4" ], {}), false);
	assert.equal(page.count("setInitAction"), 0);
	assert.match(text(page), /no answer in time.*nothing was applied/);
});

test("the import names Unsaved Changes only when its own file waits there", async () => {
	const file6 = { name: "dhcp6", kind: "file" };

	for (const [ waiting, written, waits ] of [
		[ [ FILE ], [ "dhcp4" ], true ],
		[ [ file6 ], [ "dhcp4" ], false ],
		[ [ FILE, file6 ], [ "dhcp4", "dhcp6" ], true ],
		[ [ { name: "dhcp4", kind: "on" } ], [ "dhcp4" ], false ],
		[ [], [ "dhcp4" ], false ],
		[ null, [ "dhcp4" ], true ]
	]) {
		const page = harness({ refresh: waiting });

		await loadPage("view.kea.import-dnsmasq", page.env).report({ result: true, changed: true, imported: 3, written });
		assert.equal(/Apply them with Unsaved Changes/.test(text(page)), waits);
		assert.equal(/when it is started, on the Services page/.test(text(page)), !waits);
	}
});

test("Save & Apply of a file whose daemon does not run applies what else waits", async () => {
	const ON6 = { name: "dhcp6", kind: "on" };
	const FILE6 = { name: "dhcp6", kind: "file", revision: "1" };
	const OFF = { enabled: false, running: false };
	const STOPPED = "kea-dhcp6: configuration saved. The service is not running; start it from the Services page.";
	const APPLIED = ": configuration saved and applied.";

	for (const [ waiting, dhcp4, dhcp6, reloads, done, expected, since, known ] of [
		/* It was switched on before, and the reload starts it. */
		[ [ ON6 ], ON, IDLE, 1, true, [ "kea-dhcp6" + APPLIED ], ON ],
		/* The file of another daemon waits, or the switch of one */
		[ [ FILE ], ON, OFF, 1, false, [ "kea-dhcp4" + APPLIED, STOPPED ] ],
		[ [ { name: "dhcp_ddns", kind: "off" } ], ON, OFF, 1, false, [ "Kea" + APPLIED, STOPPED ] ],
		/* It had ended by itself, and the reload starts it again for its new file. */
		[ [ FILE ], ON, IDLE, 1, true, [ "kea-dhcp4" + APPLIED, "kea-dhcp6" + APPLIED ], ON ],
		[ [ FILE ], ON, IDLE, 1, false, [ "kea-dhcp4" + APPLIED, "kea-dhcp6: configuration saved." ], TIMEOUT ],
		/* Nothing else waits, or nobody knows, or nothing runs. */
		[ [], ON, OFF, 0, false, [ STOPPED ] ],
		[ null, ON, OFF, 0, false, [ STOPPED ] ],
		[ [], IDLE, OFF, 0, false, [ STOPPED ] ],
		[ [ ON6 ], IDLE, IDLE, 0, false, [ STOPPED ] ],
		/* Two answers that are not of the same moment: it comes to an end. */
		[ [ FILE6 ], ON, OFF, 0, false, [ STOPPED, STOPPED ] ],
		/* The service of a pair knows of another change, or of the end of this daemon only later. */
		[ [], ON, OFF, 1, false, [ "kea-dhcp4" + APPLIED, STOPPED ], null, "dhcp4" ],
		[ null, ON, OFF, 1, false, [ "Kea" + APPLIED, STOPPED ], null, "services" ],
		[ [], ON, OFF, 0, false, [ STOPPED ], null, "dhcp6" ]
	]) {
		let services = { dhcp4, dhcp6 };
		let asked = 0;
		const page = harness({
			/* After the reload it is asked twice: how the daemons fare, and how this one does. */
			getServices: () => (since === TIMEOUT && page.count("setInitAction") && ++asked > 1 ? TIMEOUT() : services),
			getWaitingRaw: waiting || [], refresh: waiting, getConfigRaw: {},
			getPairDetails: known ? { me: "a", problems: [ { node: "a", item: known, code: "not-applied" } ] } : {},
			ask: () => assert.fail("nothing that runs would stop"),
			setInitAction: (action) => {
				assert.equal(action, "reload");
				services = since ? { dhcp4: ON, dhcp6: ON } : services;

				return { result: true };
			}
		});

		/* What the backend said of the file is about a daemon that does not run. */
		assert.equal(await page.backend.applyConfigs([ "dhcp6" ], { dhcp6: STOPS.warnings }), done);
		assert.deepEqual(page.told.map((one) => one.text), expected);
		assert.equal(page.count("setInitAction"), reloads);
		assert.ok(page.count("refresh") > 0, "the note at the top is asked for again");
	}
});

test("a reload that was done is not told as nothing when the restart after it was not", async () => {
	const all = { dhcp4: ON, dhcp6: ON };
	const sent = [];
	let page = harness({
		getServices: all, ask: () => true, getWaitingRaw: [ FILE, { name: "dhcp6", kind: "file" } ],
		setInitAction: (action, anyway) => {
			sent.push(`${action} ${anyway}`);

			return action === "reload" ? { result: true, left: [ "dhcp6" ] } : anyway ? DENIED() : { result: false, reason: "partner-away" };
		}
	});

	assert.equal(await page.backend.applyConfigs([ "dhcp4" ], {}), false);
	assert.deepEqual(sent, [ "reload false", "restart false", "restart true" ]);
	assert.match(text(page), /^Kea was not restarted: this user has no permission for it\. \| kea-dhcp6 goes on with the configuration it had/);
	assert.match(text(page), / \| kea-dhcp4: configuration saved and applied\.$/);
	assert.doesNotMatch(text(page), /nothing was applied|Nothing was changed/);
	assert.deepEqual(page.events, [ "kea-applied" ]);

	/* A restart without an answer may still be carried out, and that is what is said. */
	page = harness({
		getServices: all, getWaitingRaw: [ FILE ],
		setInitAction: (action) => (action === "reload" ? { result: true, left: [ "dhcp4" ] } : TIMEOUT())
	});

	assert.equal(await page.backend.applyConfigs([ "dhcp4" ], {}), false);
	assert.match(text(page), /^kea-dhcp4: .*It may still carry this out/);
});

test("switches that are set back to what Kea runs with restart nothing", async () => {
	const both = { dhcp4: ON, dhcp6: ON };
	const waits = (node, item) => ({ me: "a", problems: [ { node, code: "not-applied", item } ] });
	const ALREADY = /^Kea service settings saved\. Kea runs with them already\.$/;
	const DONE = /^Kea init action completed\./;

	for (const [ waiting, services, pair, restarts ] of [
		[ [], both, {}, 0 ],
		[ [], both, waits("b", "services"), 0 ],
		/* The switches or a file wait, nobody knows, or one is to run and does not. */
		[ [ { name: "dhcp6", kind: "on" } ], both, {}, 1 ],
		[ [ FILE ], both, {}, 1 ],
		[ null, both, {}, 1 ],
		[ [], { dhcp4: ON, dhcp6: IDLE }, {}, 1 ],
		/* The service of a pair knows of a change, or gives no answer. */
		[ [], both, waits("a", "services"), 1 ],
		[ [], both, TIMEOUT, 1 ]
	]) {
		let now = services;
		const page = servicesPage({
			getServices: () => now, getWaitingRaw: waiting || [], refresh: waiting, getPairDetails: pair,
			setInitAction: (action) => {
				assert.equal(action, "restart");
				now = both;

				return { result: true };
			}
		}, { dhcp4: ON, dhcp6: { enabled: false, running: true } });

		page.view.pendingServices = { dhcp6: true };
		await page.view.saveAndApply();
		assert.equal(page.count("setInitAction"), restarts);
		assert.match(text(page), restarts ? DONE : ALREADY);
	}
});

test("what ha-cluster did is told however the daemons fare", async () => {
	const FAILED = /ha-cluster could not bring its firewall rules up to date/g;
	const TOLD = /ha-cluster was told to bring its firewall rules up to date/g;
	const OFF = { enabled: false, running: false };

	for (const [ after, left, expected ] of [
		[ ON, [], /^kea-dhcp4: configuration saved and applied\./ ],
		[ IDLE, [], /kea-dhcp4: the service is not running after the reload/ ],
		[ OFF, [], /kea-dhcp4: configuration saved\. The daemon is switched off/ ],
		[ ON, [ "dhcp4" ], /kea-dhcp4 goes on with the configuration it had/ ],
		[ TIMEOUT, [], /Whether it runs since is not known/ ]
	]) {
		for (const [ worked, note ] of [ [ false, FAILED ], [ true, TOLD ], [ undefined, null ] ]) {
			let reloaded = false;
			const page = harness({
				getServices: () => (!reloaded ? { dhcp4: ON } : typeof after === "function" ? after() : { dhcp4: after }),
				getWaitingRaw: [ FILE ], ask: () => false,
				setInitAction: (action) => {
					if (action === "restart")
						return { result: false, reason: "partner-away" };

					reloaded = !left.length || !left.includes("dhcp4");

					return { result: true, left, ...(worked === undefined ? {} : { cluster_firewall: worked }) };
				}
			});

			await page.backend.applyConfigs([ "dhcp4" ], {});

			const said = page.told.map((one) => one.text);

			assert.ok(said.some((one) => expected.test(one)), said.join(" | "));
			assert.equal((text(page).match(FAILED) || []).length, note === FAILED ? 1 : 0, said.join(" | "));
			assert.equal((text(page).match(TOLD) || []).length, note === TOLD ? 1 : 0, said.join(" | "));
		}
	}
});

test("the form of an empty file is for a file that does not exist, and for no other", async () => {
	const error = "the file is too large to be shown";

	for (const [ reply, shown ] of [
		[ { result: false, error: "config file does not exist", missing: true }, true ],
		[ { result: true, content: "{}", revision: "1" }, true ],
		[ { result: false, error }, false ],
		[ { result: false, error: "failed to read the config file" }, false ],
		[ { result: false }, false ]
	]) {
		const page = harness({ getConfigRaw: reply, getStatus: {}, getNetworkInterfaces: {}, nodes: {}, saveConfig: { result: true } });

		page.env.E = live;

		const view = loadPage("kea.editor", { ...page.env, widgets: { notice: (kind, nodes) => nodes }, hatab: {} }).createView("dhcp4").prototype;
		const data = await view.load();

		view.interfaces = [];
		view.status = {};
		view.noticesNode = live("div", {}, []);
		view.setConfig(data[0]);
		view.renderNotices();
		assert.equal(!view.parseError && !!view.global, shown);

		if (shown)
			continue;

		assert.equal(textOf(view.noticesNode).trim(), reply.error || "Failed to load Kea config.");
		assert.deepEqual([ view.tabs, view.showsHa() ], [ [], false ]);
		await view.save(false);
		assert.equal(page.count("saveConfig"), 0, "and nothing is saved from it");
	}
});

test("a list of leases that was cut is told as that, with the number of all", async () => {
	const lease = (n) => ({
		address: "192.0.2." + n, hwaddr: "00:00:5e:00:53:01", hostname: "client-" + n, subnet_id: 1, type: "address",
		state: n === 1 ? "declined" : "active", valid_lifetime: 100, expires: 1000 + n
	});
	const items = Array.from({ length: 14 }, (none, i) => lease(i + 1));
	const reply = (dhcp4) => ({ time: 1000, dhcp4: { exists: true, file: "leases4", ...dhcp4 }, dhcp6: { exists: false, items: [] } });
	const none = { count: 0, active: 0, truncated: false, items: [] };

	/* LuCI has it for every string. */
	Object.defineProperty(String.prototype, "format", {
		configurable: true, writable: true, value: function(...args) {
			return this.replace(/%[a-z]/g, () => String(args.shift()));
		}
	});

	try {
		for (const [ dhcp4, inUse, status, overview, leases ] of [
			[ { count: 1900, active: 1850, truncated: true, items }, 1850,
				/The 13 leases given out last of 1850\./, /The 10 leases given out last of 1850\./,
				/DHCPv4 \(1900\).*14 of 1900 leases are shown: those in use first, and the ones given out last\./ ],
			[ { count: 14, active: 13, truncated: false, items }, 13, null, /The 10 leases given out last of 13\./, /DHCPv4 \(14\)/ ],
			/* An answer without the number */
			[ { count: 14, truncated: false, items }, 13, null, /The 10 leases given out last of 13\./, /DHCPv4 \(14\)/ ],
			/* Another database */
			[ { ...none, note: "no-memfile", file: null }, 0, null, null, /DHCPv4 \(0\)/ ]
		]) {
			const page = harness({ getLeases: reply(dhcp4) });
			const tables = [];

			Object.assign(page.env, {
				E: live, network: {},
				cbi_update_table: (node, rows) => tables.push(rows)
			});
			page.env.leasetable = loadPage("kea.leasetable", page.env);

			const answer = await page.backend.getLeases();
			const all = textOf(page.env.leasetable.render(answer, null, {}));
			const view = loadPage("view.kea.overview", page.env);

			view.leaseNode = live("div", {}, []);
			view.renderLeases(answer, null);

			const list = loadPage("view.kea.leases", page.env);

			list.render(answer);

			const shown = [ all, textOf(view.leaseNode), textOf(list.node) ];

			assert.match(shown[1], new RegExp(`In use: ${inUse} DHCPv4 and 0 DHCPv6 leases\\.`));
			[ status, overview, leases ].forEach((expected, i) => (expected ? assert.match(shown[i], expected) :
				assert.doesNotMatch(shown[i], /given out last/)));

			if (!dhcp4.truncated)
				assert.doesNotMatch(shown[2], /leases are shown/);

			assert.doesNotMatch(shown.join(" "), /\bnull\b/);

			/* The newest of those that came */
			if (overview)
				assert.match(String(tables[1][0][1]), /client-14/);
		}
	} finally {
		delete String.prototype.format;
	}
});

test("Configuration shows why there is no file, and begins with one that exists", async () => {
	const list = (...exist) => ({ items: [ "dhcp4", "dhcp6" ].map((name, i) => ({ name, exists: exist[i] })) });
	const file = { result: true, content: "{}", revision: "1", path: "/etc/kea/x.conf" };
	const large = { result: false, error: "the file is too large to be shown" };

	for (const [ items, reply, asked, expected ] of [
		[ list(false, true), file, "dhcp6", /x\.conf/ ],
		[ list(true, true), file, "dhcp4", /x\.conf/ ],
		[ list(true, true), large, "dhcp4", /^ *the file is too large to be shown *$/ ],
		[ list(false, false), { result: false, missing: true, error: "config file does not exist" }, "dhcp4", /^ *config file does not exist *$/ ],
		[ list(true, true), TIMEOUT, "dhcp4", /^ *The router gave no answer in time .*the file is not shown/ ]
	]) {
		const names = [];
		const page = harness({
			getConfigList: items, listBackups: {},
			getConfigRaw: (name) => {
				names.push(name);

				return typeof reply === "function" ? reply() : reply;
			}
		});

		page.env.E = live;

		const view = loadPage("view.kea.configuration", page.env);

		view.render(await view.load());
		await turns(3);
		assert.deepEqual([ names, view.selector.value ], [ [ asked ], asked ]);
		assert.match(textOf(view.editorNode), expected);
		assert.doesNotMatch(textOf(view.editorNode), /Loading/);
		assert.equal(page.told.length, 0, "it is told once, and in the page");
	}

	/* With a file in the editor that one stays, and the reason is a message. */
	const page = harness({ getConfigList: list(true, true), listBackups: {}, getConfigRaw: (name) => (name === "dhcp4" ? file : large) });

	page.env.E = live;

	const view = loadPage("view.kea.configuration", page.env);

	view.render(await view.load());
	await turns(3);
	view.selector.value = "dhcp6";
	await view.loadConfig("dhcp6");
	assert.deepEqual([ view.selector.value, view.currentName ], [ "dhcp4", "dhcp4" ]);
	assert.match(text(page), /too large to be shown/);
	assert.match(textOf(view.editorNode), /x\.conf/);
});

test("the log needs a permission only for who has none", async () => {
	for (const [ reply, expected, wrong ] of [
		[ TIMEOUT, NO_ANSWER, /permission|No Kea messages/ ],
		[ STATUS, NO_ANSWER, /permission|No Kea messages/ ],
		[ DENIED, /requires permission to view raw Kea configuration/, NO_ANSWER ],
		[ { lines: [], outputs: {} }, /No Kea messages in the system log/, /permission|no answer/ ]
	]) {
		const page = harness({ getLog: reply });

		Object.assign(page.env, { E: live, network: {}, leasetable: {} });

		const view = loadPage("view.kea.overview", page.env);

		view.logNode = live("div", {}, []);
		view.renderLog(await page.backend.getLog(30));
		assert.match(textOf(view.logNode), expected);
		assert.doesNotMatch(textOf(view.logNode), wrong);
	}
});

test("Reserve IP for a daemon that does not run applies nothing else", async () => {
	for (const [ dhcp4, reloads ] of [ [ { enabled: false, running: false }, 0 ], [ ON, 1 ] ]) {
		const page = harness({
			reserveLease: { result: true, warnings: [] }, getServices: { dhcp4, dhcp6: ON }, getPairDetails: {},
			getWaitingRaw: [ { name: "dhcp6", kind: "off" } ], refresh: [ { name: "dhcp6", kind: "off" } ], setInitAction: { result: true }
		});

		assert.equal(await page.backend.reserveLease("dhcp4", "00:00:5e:00:53:01", "192.0.2.10", ""), true);
		assert.equal(page.count("setInitAction"), reloads);
		assert.match(text(page), reloads ? /saved and applied/ :
			/^kea-dhcp4: configuration saved\. The service is not running; start it from the Services page\.$/);
	}
});

test("a file that only the service of a pair knows of is asked about as well", async () => {
	const pair = (...items) => ({ me: "a", problems: items.map((item) => ({ node: "a", item, code: "not-applied" })) });
	const listen = [ { code: "socket-retries", value: "eth0", effect: "no-listen" } ];

	for (const [ waiting, items, answer, asked, reloads, looks, expected ] of [
		[ [], pair("dhcp4"), { result: true, warnings: STOPS.warnings }, true, 0, 1, /^kea-dhcp4: configuration saved, not applied/ ],
		[ [], pair("dhcp4"), { result: true, warnings: listen }, false, 1, 1, /saved and applied/ ],
		/* One that does not run cannot stop. */
		[ [], pair("services", "dhcp6"), {}, false, 1, 1, /saved and applied/ ],
		[ [ FILE ], pair("dhcp4"), {}, false, 1, 1, /saved and applied/ ]
	]) {
		let question = null;
		const page = harness({
			getServices: { dhcp4: ON, dhcp6: { enabled: false, running: false } }, getWaitingRaw: waiting, getPairDetails: items,
			getConfigRaw: answer, setInitAction: { result: true },
			ask: (title, nodes) => {
				question = textOf(nodes);

				return false;
			}
		});

		await page.backend.applyWaiting();
		assert.equal(!!question, asked);
		assert.deepEqual([ page.count("setInitAction"), page.count("getConfigRaw") ], [ reloads, looks ]);
		assert.match(text(page), expected);

		if (asked)
			assert.match(question, /kea-dhcp4 is running, and it is expected to stop.*mysql/);
	}
});

test("before Kea reads its files the user is asked about every daemon that would stop", async () => {
	const BROKEN = { result: true, content: "{", revision: "2", valid: false, validation: "syntax error at 1.2", warnings: [] };
	const NOSTART = { ...GOOD, warnings: STOPS.warnings };
	const SIX = { name: "dhcp6", kind: "file", revision: "1", warnings: [] };
	const both = { dhcp4: ON, dhcp6: ON };
	const refused = /kea-dhcp4 is running, and its configuration file does not pass the check of Kea.*syntax error at 1\.2/;
	const stops = /kea-dhcp4 is running, and it is expected to stop.*mysql/;
	const unknown = (why) => new RegExp("kea-dhcp4 is running, and its configuration file could not be checked \\(" + why);
	const ways = {
		waiting: (page) => page.backend.applyWaiting(),
		write: (page) => page.backend.write("dhcp6", {}, true, "1"),
		reserve: (page) => page.backend.reserveLease("dhcp6", "00:01", "fd00::1", ""),
		reload: (page) => page.backend.reloadKea("reload"),
		restart: (page) => page.backend.reloadKea("restart"),
		start: (page) => page.backend.reloadKea("start")
	};
	const run = async (way, services, four, yes, waiting) => {
		const questions = [];
		const looks = [];
		const page = harness({
			getServices: services, getPairDetails: {}, getWaitingRaw: waiting || [ SIX ],
			saveConfig: { result: true, warnings: [] }, reserveLease: { result: true, warnings: [] },
			getConfigRaw: (name) => {
				looks.push(name);

				return name !== "dhcp4" ? GOOD : typeof four === "function" ? four() : four;
			},
			setInitAction: { result: true },
			ask: (title, nodes) => {
				questions.push(textOf(nodes));

				return yes;
			}
		});

		await ways[way](page);

		return { questions, looks, reloads: page.count("setInitAction"), text: text(page) };
	};

	/* Somebody broke the file of dhcp4 by hand, and dhcp6 is what is to be applied. */
	for (const way of Object.keys(ways)) {
		for (const [ four, expected ] of [
			[ BROKEN, refused ], [ NOSTART, stops ], [ TIMEOUT, unknown("XHR request timed out") ],
			[ { result: false, error: "the file is too large to be shown" }, unknown("the file is too large to be shown") ],
			[ { result: false, missing: true, error: "config file does not exist" }, unknown("config file does not exist") ]
		]) {
			const no = await run(way, both, four, false);
			const yes = await run(way, both, four, true);

			assert.equal(no.questions.length, 1, way);
			assert.match(no.questions[0], expected, way);
			assert.equal(no.reloads, 0, way + ": nothing is reloaded after a no");
			assert.doesNotMatch(no.text, /saved and applied/, way);
			assert.equal(yes.reloads, 1, way);
			/* What was checked when it was saved a moment ago is not checked again, and the others are for all. */
			assert.deepEqual(no.looks, [ "write", "reserve" ].includes(way) ? [ "dhcp4" ] : [ "dhcp4", "dhcp6" ], way);
		}

		assert.deepEqual((await run(way, both, GOOD, false)).questions, [], way);
	}

	/* It was saved on a page and broken by hand after that: the note has no warnings then. */
	const own = await run("waiting", both, BROKEN, false, [ { ...SIX, name: "dhcp4" } ]);

	assert.match(own.questions[0], refused);
	assert.equal(own.reloads, 0);

	/* The note knows it, and the check gives no answer. */
	assert.match((await run("waiting", both, TIMEOUT, false, [ STOPS ])).questions[0], stops);

	/* Who may not have a file checked may not reload Kea either. */
	for (const way of [ "reload", "restart", "start" ]) {
		let questions = 0;
		const page = harness({
			getServices: both, getWaitingRaw: DENIED, getConfigRaw: DENIED, setInitAction: DENIED, ask: () => ++questions > 0
		});
		const result = await ways[way](page);

		assert.deepEqual([ questions, result.refused, page.count("setInitAction") ], [ 0, true, 0 ], way);
		assert.match(String(result.error), /this user has no permission for it/);
	}

	/* The note knows of the setting, and the daemon was switched off since. */
	const off = await run("waiting", { dhcp4: { enabled: false, running: true }, dhcp6: ON }, NOSTART, false,
		[ STOPS, { name: "dhcp4", kind: "off" } ]);

	assert.deepEqual([ off.questions, off.reloads ], [ [], 1 ]);

	/* One that does not run cannot stop, and one that is switched off is to stop. */
	for (const dhcp4 of [ IDLE, { enabled: false, running: true } ]) {
		const found = await run("reload", { dhcp4, dhcp6: ON }, BROKEN, false);

		assert.deepEqual([ found.questions, found.looks, found.reloads ], [ [], [ "dhcp6" ], 1 ]);
	}
});

test("a Kea that is stopped while its files are checked is not started again", async () => {
	const ran = { dhcp4: ON, dhcp6: ON }, gone = { dhcp4: IDLE, dhcp6: IDLE };

	for (const [ action, press, expected ] of [
		[ "start", null, /^The service is not running; start it from the Services page\.$/ ],
		[ "restart", null, /^The service is not running; start it from the Services page\.$/ ],
		[ "reload", null, /^The service is not running; start it from the Services page\.$/ ],
		[ "write", (page) => page.backend.write("dhcp6", {}, true, "1"), /^kea-dhcp6: configuration saved\. The service is not running; start it/ ]
	]) {
		let services = ran;
		const page = servicesPage({
			getServices: () => services, runs: () => services, getWaitingRaw: [], saveConfig: { result: true, warnings: [] }, setInitAction: { result: true },
			getConfigRaw: () => {
				/* On this page or in another tab */
				services = gone;

				return GOOD;
			}
		}, ran);

		await (press ? press(page) : page.view.handleInitAction(action));
		assert.equal(page.count("setInitAction"), 0, action);
		/* The page knows it by itself here, and does not have the router find out. */
		assert.deepEqual(page.halted, [], action);
		assert.match(text(page), expected, action);
	}

	/* While it is asked for what waits, which can take a second, and right before the command */
	for (const [ press, expected ] of [
		[ (page) => page.backend.write("dhcp4", {}, true, "1"), /^kea-dhcp4: configuration saved\. The service is not running; start it/ ],
		[ (page) => page.backend.applyWaiting(), /^kea-dhcp4: configuration saved\. The service is not running; start it/ ],
		[ (page) => page.view.handleInitAction("start"), /^The service is not running; start it from the Services page\.$/ ],
		[ (page) => page.view.handleInitAction("restart"), /^The service is not running; start it from the Services page\.$/ ],
		[ (page) => page.view.handleInitAction("reload"), /^The service is not running; start it from the Services page\.$/ ]
	]) {
		for (const last of [ "getWaitingRaw", "getServices" ]) {
			let services = ran, order = [];
			const answer = (method, reply) => () => {
				const now = reply();

				order.push(method);

				/* Only what comes after the first look counts, and that look comes first. */
				if (last === "getWaitingRaw" ? order.join().endsWith("getServices,getWaitingRaw") : order.join().endsWith("getWaitingRaw,getServices"))
					services = gone;

				return now;
			};
			const page = servicesPage({
				getServices: answer("getServices", () => services), runs: () => services, getWaitingRaw: answer("getWaitingRaw", () => [ FILE ]),
				getPairDetails: {}, saveConfig: { result: true, warnings: [] }, setInitAction: { result: true }
			}, ran);

			await press(page);
			assert.equal(services, gone);
			assert.equal(page.count("setInitAction"), 0, last);
			assert.match(text(page), expected);
		}
	}

	/* While the router looks whether a daemon was left alone by the reload */
	let services = ran;
	const left = harness({
		getServices: () => services, runs: () => services, getPairDetails: {}, getWaitingRaw: [ FILE ],
		setInitAction: () => {
			services = gone;

			return { result: true, left: [ "dhcp4" ] };
		}
	});

	await left.backend.applyWaiting();
	assert.equal(left.count("setInitAction"), 1);
	assert.match(text(left), /The service is not running; start it/);

	/* Of a switch no configuration was saved */
	const OFF = { name: "dhcp6", kind: "off" }, SWITCHES = "Kea service settings saved. Start Kea manually when ready.";

	for (const [ items, expected ] of [
		[ [ OFF ], SWITCHES ],
		[ [ FILE, OFF ], SWITCHES + " | kea-dhcp4: configuration saved. The service is not running; start it from the Services page." ]
	]) {
		let looked = 0;
		const page = harness({ getServices: () => (looked++ > 1 ? gone : ran), runs: () => (looked > 1 ? gone : ran), getPairDetails: {},
			getWaitingRaw: items, setInitAction: { result: true } });

		assert.equal(await page.backend.applyWaiting(), false);
		assert.deepEqual([ page.count("setInitAction"), text(page) ], [ 0, expected ]);
	}

	/* Of a Kea that did not run nothing is checked, and Start starts it. */
	for (const action of [ "start", "restart", "reload" ]) {
		const page = servicesPage({ getServices: gone, runs: () => gone, getWaitingRaw: [], setInitAction: { result: true } }, gone);

		await page.view.handleInitAction(action);
		assert.deepEqual([ page.count("setInitAction"), page.count("getConfigRaw") ], [ 1, 0 ]);
	}
});

test("after a no to a restart Services says of the switches what is so", async () => {
	for (const [ waiting, dhcp4, expected ] of [
		[ [], IDLE, /^Kea service settings saved\. kea-dhcp4 is switched on and does not run: restart Kea to start it\.$/ ],
		[ [ FILE ], ON, /^Kea service settings saved\. Kea runs with them already\.$/ ],
		[ [ { name: "dhcp6", kind: "on" } ], ON, /^Kea service settings saved, not applied yet\./ ]
	]) {
		const page = servicesPage({
			getServices: { dhcp4, dhcp6: ON }, getWaitingRaw: waiting, refresh: waiting, getPairDetails: {},
			ask: () => false, setInitAction: { result: false, reason: "partner-away" }
		}, { dhcp4, dhcp6: { enabled: false, running: true } });

		page.view.pendingServices = { dhcp6: true };
		await page.view.saveAndApply();
		assert.match(text(page), expected);

		/* A button is no word about the switches. */
		page.told.length = 0;
		await page.view.handleInitAction("restart");
		assert.equal(page.told.length, 0);
	}
});

/* The raw editor with "files" for getConfigRaw, and as it is once the first one was asked for */
async function rawEditor(handlers) {
	const page = harness({
		getConfigList: { items: [ "dhcp4", "dhcp6" ].map((name) => ({ name, exists: true })) }, listBackups: {}, getPairDetails: {}, ...handlers
	});

	page.env.E = live;
	page.view = loadPage("view.kea.configuration", page.env);
	page.view.render(await page.view.load());
	await turns(4);

	return page;
}

test("Save & Apply applies what waits also where the file of the page is not shown", async () => {
	const file6 = { name: "dhcp6", kind: "file" };
	const handlers = { getServices: { dhcp6: ON }, getWaitingRaw: [ file6 ], setInitAction: { result: true } };

	for (const reply of [ TIMEOUT, { result: false, error: "the file is too large to be shown" }, { result: true, content: "{", revision: "1" } ]) {
		const pages = [];

		/* One with an error in it is shown in the raw editor. */
		if (!reply.result)
			pages.push(await rawEditor({ ...handlers, getConfigRaw: reply }));

		const form = harness({ ...handlers, getConfigRaw: reply, getPairDetails: {} });

		form.view = loadPage("kea.editor", { ...form.env, widgets: {}, hatab: {} }).createView("dhcp4").prototype;
		form.view.interfaces = [];
		form.view.setConfig(await form.backend.getConfig("dhcp4"));
		pages.push(form);

		for (const page of pages) {
			await page.view.save(false);
			assert.equal(text(page), "There are no changes to save.");
			assert.equal(page.count("setInitAction"), 0);
			await page.view.save(true);
			assert.match(page.last(), /^kea-dhcp6: configuration saved and applied\./);
			assert.deepEqual([ page.count("setInitAction"), page.count("saveConfig") ], [ 1, 0 ]);
		}
	}
});

test("a saved text is no change by somebody else when the file cannot be loaded again", async () => {
	let lost = false;
	const saves = [];
	const page = await rawEditor({
		getConfigRaw: () => (lost ? TIMEOUT() : { result: true, content: "{}", revision: "1" }),
		saveConfig: (name, content, base) => {
			saves.push([ content, base ]);
			lost = true;

			return { result: true, revision: "2", warnings: [] };
		},
		getServices: { dhcp4: ON }, getWaitingRaw: [ FILE ], refresh: [ FILE ], setInitAction: { result: true }
	});

	page.view.textarea.value = '{ "a": 1 }';
	await page.view.save(false);
	assert.match(page.last(), /gave no answer in time.*the file is not shown/);
	assert.equal(page.view.textarea.value, '{ "a": 1 }');

	/* Nothing new to save, so what waits is applied. */
	await page.view.save(true);
	assert.match(page.last(), /saved and applied/);
	assert.deepEqual([ saves, page.count("setInitAction") ], [ [ [ '{ "a": 1 }', "1" ] ], 1 ]);

	/* And the next change is made from what was saved. */
	page.view.textarea.value = '{ "a": 2 }';
	await page.view.save(false);
	assert.deepEqual(saves[1], [ '{ "a": 2 }', "2" ]);
});

test("the list of the raw editor names the file that is in it", async () => {
	const waiting = [];
	const page = await rawEditor({
		getConfigRaw: (name) => {
			const file = { result: true, content: "{}", revision: "1", path: name };

			return name === "dhcp6" ? new Promise((resolve) => waiting.push(() => resolve(file))) : file;
		}
	});

	/* Reset, while the file that was chosen is on its way */
	page.view.selector.value = "dhcp6";

	const chosen = page.view.loadConfig("dhcp6");

	await page.view.handleReset();
	waiting[0]();
	await chosen;
	assert.deepEqual([ page.view.currentName, page.view.selector.value ], [ "dhcp4", "dhcp4" ]);
	assert.match(textOf(page.view.editorNode), /dhcp4/);

	/* And without that it is the file that was chosen. */
	page.view.selector.value = "dhcp6";

	const again = page.view.loadConfig("dhcp6");

	waiting[1]();
	await again;
	assert.deepEqual([ page.view.currentName, page.view.selector.value ], [ "dhcp6", "dhcp6" ]);
});

test("what a daemon says of itself stays when it is not told again", async () => {
	const deaf = { dhcp4: { reachable: true, sockets: { status: "failed", errors: [ "no socket on br-lan" ] } } };

	for (const silent of [ TIMEOUT, STATUS ]) {
		let state = deaf, applied;
		const page = harness({ getStatus: {}, getLeases: {}, getDaemonState: () => (typeof state === "function" ? state() : state === STATUS ? STATUS : state), validate: {}, getLog: {} });

		Object.assign(page.env, { E: live, network: { getHostHints: () => Promise.resolve(null) }, leasetable: { countActive: () => 0, render: () => null } });
		page.env.document.addEventListener = (name, fn) => (applied = fn);

		const view = loadPage("view.kea.overview", page.env);

		view.render(await view.load());
		assert.match(textOf(view.stateNode), /does not serve everywhere.*no socket on br-lan/);
		state = silent;
		applied();
		await turns(3);
		assert.match(textOf(view.stateNode), /does not serve everywhere.*no socket on br-lan/);
		state = {};
		applied();
		await turns(3);
		assert.doesNotMatch(textOf(view.stateNode), /br-lan/);

		/* On the first look there is nothing to stay. */
		state = silent;
		assert.match(textOf(view.render(await view.load())), NO_ANSWER);

		const services = servicesPage({ getServices: { dhcp4: ON }, getDaemonState: silent }, { dhcp4: ON });

		services.view.daemons = deaf;
		await services.view.refresh();
		assert.deepEqual([ services.view.daemons, services.view.unanswered ], [ deaf, true ]);
	}
});

test("a list of backups or interfaces that was not told is not shown as an empty one", async () => {
	const NONE = /No backups yet/;
	const file = { result: true, content: "{}", revision: "1" };

	for (const [ reply, silent ] of [ [ TIMEOUT, true ], [ STATUS, true ], [ { items: [] }, false ] ]) {
		const raw = await rawEditor({ getConfigRaw: file, listBackups: reply });

		assert.equal(NONE.test(textOf(raw.view.editorNode)), !silent);
		assert.equal(NO_ANSWER.test(textOf(raw.view.editorNode)), silent);

		const page = harness({ getConfigRaw: file, getStatus: {}, getNetworkInterfaces: reply, nodes: {} });

		page.env.E = live;

		const view = loadPage("kea.editor", { ...page.env, widgets: { notice: (kind, nodes) => live("div", {}, nodes) }, hatab: {} }).createView("dhcp4").prototype;

		view.redraw = () => {};
		view.render(await view.load());
		view.noticesNode = live("div", {}, []);
		view.renderNotices();
		assert.equal(/no answer in time about its interfaces/.test(textOf(view.noticesNode)), silent);
		assert.deepEqual([ view.tabs, view.parseError ], [ [], null ]);
	}
});

test("warnings and entries that are not listed are told by their number", async () => {
	const page = harness({});
	const warnings = [ { code: "log-path", value: "/tmp/x", directory: "/var/log/kea", effect: "no-start" },
		{ code: "more", value: 7, effect: "no-start" }, { code: "more", value: 9, effect: "no-listen" } ];

	page.env.E = live;
	page.backend = loadPage("kea.backend", page.env);
	assert.match(textOf(page.backend.renderWarnings(warnings)),
		/does not start with it:.*7 more of this kind are not listed\. .*without listening after a boot:.*9 more of this kind are not listed\./);

	for (const [ more, selectable, expected ] of [
		[ 12, true, /12 more entries are not listed\. Those that can be imported are listed first\./ ],
		[ 12, false, /12 more entries are not listed\. None of them can be imported\./ ], [ 0, true, null ], [ undefined, true, null ]
	]) {
		const entries = [ { key: "a:dhcp4", name: "a", family: "dhcp4", status: selectable ? "ready" : "blocked", selectable, notes: [] } ];
		const view = loadPage("view.kea.import-dnsmasq", harness({ importDnsmasqDryRun: { files: {}, entries, more } }).env);

		view.tableNode = live("div", {}, []);
		view.setPreview(await view.load());
		view.renderTable();
		assert.match(textOf(view.tableNode), expected || /^(?!.*are not listed)/);
	}
});

test("Overview does not say that there are no results when the check was not told", async () => {
	for (const [ reply, silent ] of [ [ TIMEOUT, true ], [ STATUS, true ], [ {}, false ] ]) {
		const page = harness({ getStatus: {}, getLeases: {}, getDaemonState: {}, validate: reply, getLog: {} });

		Object.assign(page.env, { E: live, network: { getHostHints: () => Promise.resolve(null) }, leasetable: { countActive: () => 0, render: () => null } });

		const view = loadPage("view.kea.overview", page.env);

		view.render(await view.load());
		await turns(3);
		assert.equal(NO_ANSWER.test(textOf(view.validationNode)), silent);
		assert.equal(/No validation results are available/.test(textOf(view.validationNode)), !silent);
	}
});

/* The note of what waits, on a page with and without the header of LuCI. */
function notePage({ header, path, waiting }) {
	const page = { asked: 0, header: [], above: [] };
	const view = { parentNode: { insertBefore: (node, before) => { assert.equal(before, view); page.above.push(node); node.remove = () => { page.above.splice(page.above.indexOf(node), 1); }; } } };
	const env = {
		rpc: { declare: () => () => { page.asked++; return Promise.resolve(waiting()); } },
		ui: { showIndicator: (id, label, open) => { page.header = [ label ]; page.open = open; }, hideIndicator: () => { page.header = []; } },
		L: { env: { sessionid: "x", requestpath: path }, require: (name) => Promise.resolve({ open: () => { page.opened = name; } }) },
		E: live,
		document: { querySelector: (selector) => ({ "#indicators": header ? {} : null, "#view": view, "#kea-note": page.above[0] || null })[selector] }
	};
	const changes = loadPage("kea.changes", env);

	page.changes = changes;
	page.preload = loadPage("preload.kea-changes", { changes });

	return page;
}

const KEA_PAGE = [ "admin", "services", "kea", "dhcp4" ];
const OTHER_PAGE = [ "admin", "system", "system" ];

test("a page asks what waits only when it can show the note", async () => {
	for (const [ header, path, expected ] of [
		[ true, KEA_PAGE, 1 ], [ true, OTHER_PAGE, 1 ], [ true, undefined, 1 ],
		[ false, KEA_PAGE, 1 ], [ false, [ "admin", "services", "kea" ], 1 ],
		[ false, OTHER_PAGE, 0 ], [ false, [ "admin", "services", "kea2" ], 0 ], [ false, [ "admin", "services" ], 0 ], [ false, undefined, 0 ]
	]) {
		const page = notePage({ header, path, waiting: () => [] });

		page.preload.__init__();
		await turns(3);
		assert.equal(page.asked, expected, JSON.stringify([ header, path ]));
	}
});

test("without the header of LuCI a page of Kea has the note above its content", async () => {
	let waits = [ { name: "dhcp4", kind: "file" } ];

	for (const header of [ true, false ]) {
		const page = notePage({ header, path: KEA_PAGE, waiting: () => waits });

		waits = [ { name: "dhcp4", kind: "file" } ];
		assert.equal((await page.changes.refresh()).length, 1);
		await page.changes.refresh();
		assert.equal(page.header.length, header ? 1 : 0);
		assert.equal(page.above.length, header ? 0 : 1);

		const button = header ? null : page.above[0].children[0];

		assert.equal(String(header ? page.header[0] : button.children[0]), "Unsaved Changes: Kea");
		await (header ? page.open() : button.attributes.click());
		assert.equal(page.opened, "kea.waiting");

		waits = [];
		await page.changes.refresh();
		assert.deepEqual([ page.header, page.above ], [ [], [] ]);
	}
});

test("a page of another application gets no note either when something on it asks", async () => {
	const page = notePage({ header: false, path: [ "admin", "status", "overview" ], waiting: () => [ { name: "dhcp4", kind: "file" } ] });

	assert.equal((await page.changes.refresh()).length, 1);
	assert.deepEqual([ page.header, page.above ], [ [], [] ]);
});

test("a refused call is known by what LuCI and luci-rs say, and no other failure is one", () => {
	const { changes } = notePage({ header: true, path: KEA_PAGE, waiting: () => [] });
	const call = "RPC call to luci.kea/getWaitingRaw failed with ";

	for (const [ message, expected ] of [
		[ call + "error -32002: Access denied", true ], [ call + "ubus code 6: Permission denied", true ],
		[ call + "ubus code 7: Request timed out", false ], [ call + "ubus code 61: x", false ], [ call + "error -32000: Object not found", false ],
		[ "XHR request timed out", false ]
	])
		assert.equal(changes.isDenied(new Error(message)), expected, message);

	assert.equal(changes.isDenied(undefined), false);
});

test("a refused question for what waits is no word that nothing does", async () => {
	for (const failed of [ "error -32002: Access denied", "ubus code 6: Permission denied", "ubus code 7: Request timed out" ]) {
		let answer = () => [ { name: "dhcp4", kind: "file" } ];
		const page = notePage({ header: false, path: KEA_PAGE, waiting: () => answer() });

		await page.changes.refresh();
		answer = () => Promise.reject(new Error("RPC call to luci.kea/getWaiting failed with " + failed));
		assert.equal(await page.changes.refresh(), null, failed);
		await assert.rejects(page.changes.ask(), { message: "RPC call to luci.kea/getWaiting failed with " + failed });
		assert.equal(page.above.length, 1);
	}
});
