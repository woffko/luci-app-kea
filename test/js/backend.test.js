// SPDX-License-Identifier: Apache-2.0

"use strict";

/*
 * What the pages say of a call that the router did not answer, and of what is
 * saved and not in force. The modules run with stand-ins for LuCI: "handlers" has
 * the reply of every call by its method, or a function that gives it.
 */

const test = require("node:test");
const assert = require("node:assert/strict");
const { loadPage } = require("./luci-loader.js");

const TIMEOUT = () => Promise.reject(new Error("XHR request timed out"));
const DENIED = () => Promise.reject(new Error("RPC call to luci.kea/x failed with error -32002: Access denied"));
/* ubus ended the call with an error, such as its own timeout */
const STATUS = Symbol("ubus status 7");

/* Text of the nodes that E() made, without the markup */
function textOf(node) {
	if (node == null || node === "")
		return "";

	if (Array.isArray(node))
		return node.map(textOf).join(" ");

	return typeof node === "object" && "children" in node ? textOf(node.children) : String(node);
}

function harness(handlers) {
	const told = [];
	const asked = [];
	const events = [];
	const reply = (method, args) => {
		const handler = handlers[method];

		asked.push(method);

		return Promise.resolve(typeof handler === "function" ? handler(...args) : handler);
	};
	/* Without "reject" LuCI gives the default of "expect" for a ubus status other than 0. */
	const declare = (options) => (...args) => reply(options.method, args).then((answer) => {
		if (answer !== STATUS)
			return answer;

		if (options.reject)
			throw new Error("RPC call to luci.kea/" + options.method + " failed with ubus code 7: Request timed out");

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
			isDenied: (err) => /-32002/.test((err && err.message) || err),
			refresh: () => ("refresh" in handlers ? reply("refresh", []) : Promise.resolve([]))
		},
		dialogs: {
			ask: (...args) => Promise.resolve("ask" in handlers ? handlers.ask(...args) : true),
			renderChanges: (lines) => "CHANGES " + lines.length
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
		told, asked, events, env,
		backend: env.backend,
		last: () => told[told.length - 1].text,
		count: (method) => asked.filter((one) => one === method).length
	};
}

function servicesPage(handlers, services) {
	const page = harness({ getStatus: {}, getDaemonState: {}, setService: true, ...handlers });

	page.view = loadPage("view.kea.services", page.env);
	page.view.renderContent = () => {};
	page.view.answered = true;
	page.view.services = services;
	page.view.pendingServices = { dhcp6: false };

	return page;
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

	/* The last one fails: Kea was told already. */
	let calls = 0;

	page = harness({
		getServices: () => (calls++ ? TIMEOUT() : { dhcp4: ON }),
		getWaitingRaw: [ FILE ], setInitAction: { result: true }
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
		refresh: [ { name: "dhcp4", kind: "file" } ]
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
		let calls = 0;
		const page = harness({
			getServices: () => (calls++ ? after : services(IDLE)),
			getWaitingRaw: items, setInitAction: { result: true }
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
	assert.match(page.last(), /gave no answer in time/);

	/* The others are saved, and the note at the top has to tell it. */
	page = servicesPage({ setService: (name) => name === "dhcp4", refresh: [], getServices: before }, before);
	page.view.pendingServices = { dhcp4: false, dhcp6: false };
	assert.equal(await page.view.savePendingServices(false), false);
	assert.equal(page.count("refresh"), 1);
});

test("Save & Apply of the switches does not start a Kea that was stopped meanwhile", async () => {
	for (const [ services, expected, actions ] of [
		[ { dhcp4: IDLE }, /Start Kea manually/, 0 ],
		[ TIMEOUT, /not applied yet/, 0 ],
		[ { dhcp4: ON }, /init action completed/, 1 ]
	]) {
		const page = servicesPage({ getServices: services, getWaitingRaw: [], setInitAction: { result: true } }, { dhcp4: ON });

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

test("who may not see the details of a pair gets what everybody may see", async () => {
	const page = harness({ getPairDetails: DENIED, getPair: { me: "a" } });

	assert.deepEqual(await page.backend.getPair(), { me: "a" });
	assert.deepEqual(await page.backend.askPair(), { me: "a" });
});

test("a call that this user may not do is not told as one without an answer", async () => {
	const page = servicesPage({ setService: DENIED, setConflictAction: DENIED, setInitAction: DENIED, moveDnsmasqLeases: DENIED,
		reserveLease: DENIED, getServices: { dhcp4: ON } }, { dhcp4: ON });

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
		let calls = 0;
		const page = harness({
			getServices: () => (calls++ < 2 ? before : after), getPairDetails: {}, getWaitingRaw: items,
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
		getServices: () => (calls++ < 2 ? before : after), getPairDetails: pair || {}, getWaitingRaw: items,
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
	for (const [ content, sent ] of [ [ "x".repeat(64000), true ], [ "x".repeat(66000), false ], [ "\n".repeat(33000), false ], [ "\u00e9".repeat(33000), false ] ]) {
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
