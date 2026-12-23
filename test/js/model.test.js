/*
 * Unit tests for luci-app-kea/htdocs/luci-static/resources/kea/model.js.
 *
 * Run with: node --test "test/js/*.test.js"
 *
 * Set KEA_STOCK_DIR to a directory holding the stock kea-dhcp4.conf and
 * kea-dhcp6.conf of a Kea package to run the round-trip checks on them too.
 */
"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");

const { loadModule } = require("./luci-loader.js");

const model = loadModule("kea.model");
const FIXTURES = path.join(__dirname, "..", "fixtures");

const INTERFACES = [
	{ name: "loopback", device: "lo", proto: "static", ipaddr: "127.0.0.1/8", ip6addr: "" },
	{ name: "lan", device: "br-lan", proto: "static", ipaddr: "192.168.1.1/24", ip6addr: "fd00:1::1/64", dhcp4_server: true },
	{ name: "guest", device: "br-guest", proto: "static", ipaddr: "192.168.50.1/24", ip6addr: "" },
	{ name: "wan", device: "eth1", proto: "dhcp", ipaddr: "", ip6addr: "" }
];

function load(name) {
	const parsed = model.parseConfig(fs.readFileSync(path.join(FIXTURES, name), "utf8"));

	assert.equal(parsed.error, null);

	return parsed.config;
}

/* Build the tabs and the global settings, let the test edit them, save. */
function roundTrip(family, config, edit) {
	const tabs = model.buildTabs(family, config, INTERFACES);
	const global = model.buildGlobal(family, config);

	if (edit)
		edit(tabs, global);

	return model.applyTabs(family, config, tabs, global);
}

function tabFor(tabs, device) {
	const tab = tabs.find((candidate) => candidate.device === device);

	assert.ok(tab, "tab for " + device);

	return tab;
}

/* Paths of every leaf that differs between two JSON values. */
function diffPaths(a, b, prefix = "") {
	if (model.deepEqual(a, b))
		return [];

	const bothObjects = a !== null && b !== null &&
		typeof a === "object" && typeof b === "object" &&
		Array.isArray(a) === Array.isArray(b);

	if (!bothObjects)
		return [ prefix || "/" ];

	const keys = new Set([ ...Object.keys(a), ...Object.keys(b) ]);
	let paths = [];

	for (const key of keys)
		paths = paths.concat(diffPaths(a[key], b[key], prefix + "/" + key));

	return paths;
}

function errorsOf(family, config, edit) {
	const result = roundTrip(family, config, edit);

	assert.ok(result.errors, "the save is refused");

	return result.errors;
}

/* ---- parsing ----------------------------------------------------------- */

test("parseConfig accepts //, # and /* */ comments and reports them", () => {
	const parsed = model.parseConfig(
		"// line\n{ # hash\n\"Dhcp4\": { /* block */ \"valid-lifetime\": 60 } }\n");

	assert.equal(parsed.error, null);
	assert.equal(parsed.hasComments, true);
	assert.deepEqual(parsed.config, { Dhcp4: { "valid-lifetime": 60 } });
});

test("parseConfig keeps comment markers inside strings", () => {
	const parsed = model.parseConfig("{ \"a\": \"http://x/#y /* z */\" }");

	assert.equal(parsed.hasComments, false);
	assert.equal(parsed.config.a, "http://x/#y /* z */");
});

test("parseConfig reports a syntax error instead of throwing", () => {
	const parsed = model.parseConfig("{ \"Dhcp4\": ");

	assert.equal(parsed.config, null);
	assert.ok(parsed.error);
});

/* ---- round trips ------------------------------------------------------- */

for (const [ family, fixture ] of [ [ "dhcp4", "kea-dhcp4-rich.conf" ], [ "dhcp6", "kea-dhcp6-rich.conf" ] ]) {
	test(family + ": saving without edits changes nothing", () => {
		const config = load(fixture);
		const result = roundTrip(family, config);

		assert.equal(result.errors, undefined);
		assert.deepEqual(result.config, config);
		assert.equal(model.serialize(result.config), model.serialize(config));
	});
}

test("dhcp4: changing one field changes only that field", () => {
	const config = load("kea-dhcp4-rich.conf");
	const result = roundTrip("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").router = "192.168.1.254";
	});

	assert.deepEqual(diffPaths(config, result.config),
		[ "/Dhcp4/subnet4/0/option-data/0/data" ]);
	assert.equal(result.config.Dhcp4.subnet4[0]["option-data"][0].data, "192.168.1.254");
});

test("dhcp4: untouched values keep their original formatting", () => {
	const config = {
		Dhcp4: {
			"valid-lifetime": 3600,
			subnet4: [
				{
					id: 1,
					subnet: "192.168.1.0/24",
					pools: [ { pool: "192.168.1.100-192.168.1.150" } ],
					"option-data": [ { name: "domain-name-servers", data: "1.1.1.1,8.8.8.8" } ],
					reservations: []
				}
			]
		}
	};
	const result = roundTrip("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").router = "192.168.1.1";
	});

	/* Only the new option is added: no interface key, no inherited timer,
	 * no reformatted pool. */
	assert.deepEqual(diffPaths(config, result.config), [ "/Dhcp4/subnet4/0/option-data/1" ]);
});

test("dhcp4: an option given by code is found and extra option fields survive", () => {
	const config = load("kea-dhcp4-rich.conf");
	const tabs = model.buildTabs("dhcp4", config, INTERFACES);
	const lan = tabFor(tabs, "br-lan");

	assert.equal(lan.domainName, "lan");
	assert.equal(lan.dnsServers, "192.168.1.1, 1.1.1.1");

	lan.domainName = "home.arpa";
	lan.dnsServers = "192.168.1.1";

	const options = model.applyTabs("dhcp4", config, tabs).config.Dhcp4.subnet4[0]["option-data"];

	assert.deepEqual(options[3], { code: 15, data: "home.arpa" });
	assert.deepEqual(options[1],
		{ name: "domain-name-servers", data: "192.168.1.1", "always-send": true });
	assert.deepEqual(options[2], { name: "ntp-servers", data: "192.168.1.1" });
});

test("dhcp4: clearing an option removes only that option", () => {
	const config = load("kea-dhcp4-rich.conf");
	const result = roundTrip("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").router = "";
	});
	const names = result.config.Dhcp4.subnet4[0]["option-data"].map((option) => option.name || option.code);

	assert.deepEqual(names, [ "domain-name-servers", "ntp-servers", 15 ]);
});

test("dhcp4: timers are written only when set and removed when cleared", () => {
	const config = load("kea-dhcp4-rich.conf");
	const tabs = model.buildTabs("dhcp4", config, INTERFACES);
	const lan = tabFor(tabs, "br-lan");

	/* The subnet has its own valid-lifetime but inherits the other timers. */
	assert.equal(lan.validLifetime, "7200");
	assert.equal(lan.renewTimer, "");
	assert.equal(lan.defaults.renewTimer, "900");

	lan.validLifetime = "";
	lan.renewTimer = "0";

	const subnet = model.applyTabs("dhcp4", config, tabs).config.Dhcp4.subnet4[0];

	assert.equal("valid-lifetime" in subnet, false);
	assert.equal(subnet["renew-timer"], 0);
	assert.equal("rebind-timer" in subnet, false);
});

test("dhcp4: a subnet without an interface is matched to the interface network", () => {
	const config = { Dhcp4: { subnet4: [ { id: 1, subnet: "192.168.50.0/24" } ] } };
	const tabs = model.buildTabs("dhcp4", config, INTERFACES);
	const guest = tabFor(tabs, "br-guest");

	assert.equal(guest.subnet, "192.168.50.0/24");

	/* Showing the matched device must not write an "interface" key. */
	assert.deepEqual(model.applyTabs("dhcp4", config, tabs).config, config);
});

/* ---- pools ------------------------------------------------------------- */

test("every pool is a row; editing one keeps the others and their extra keys", () => {
	const config = load("kea-dhcp4-rich.conf");
	const tabs = model.buildTabs("dhcp4", config, INTERFACES);
	const lan = tabFor(tabs, "br-lan");

	assert.deepEqual(lan.pools.map((row) => row.pool),
		[ "192.168.1.100 - 192.168.1.150", "192.168.1.200 - 192.168.1.220" ]);

	lan.pools[0].pool = "192.168.1.100 - 192.168.1.160";

	const result = model.applyTabs("dhcp4", config, tabs);
	const pools = result.config.Dhcp4.subnet4[0].pools;

	assert.deepEqual(diffPaths(config, result.config), [ "/Dhcp4/subnet4/0/pools/0/pool" ]);
	assert.equal(pools[0]["option-data"][0].data, "192.168.1.2");
	assert.equal(pools[1].pool, "192.168.1.200 - 192.168.1.220");
});

test("pools can be added and removed", () => {
	const config = load("kea-dhcp4-rich.conf");
	const result = roundTrip("dhcp4", config, (tabs) => {
		const lan = tabFor(tabs, "br-lan");
		const added = model.newPool();

		lan.pools.splice(1, 1);
		added.pool = "192.168.1.230 - 192.168.1.240";
		lan.pools.push(added, model.newPool());
	});

	assert.deepEqual(result.config.Dhcp4.subnet4[0].pools, [
		config.Dhcp4.subnet4[0].pools[0],
		{ pool: "192.168.1.230 - 192.168.1.240" }
	]);

	const cleared = roundTrip("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").pools = [];
	});

	assert.equal("pools" in cleared.config.Dhcp4.subnet4[0], false);
});

test("a relayed subnet with a pool in prefix notation keeps its shape", () => {
	const config = load("kea-dhcp4-rich.conf");
	const tabs = model.buildTabs("dhcp4", config, INTERFACES);
	const relayed = tabs.find((tab) => tab.subnet === "10.10.0.0/16");

	assert.equal(relayed.device, "");
	assert.equal(relayed.enabled, false);
	assert.deepEqual(relayed.pools.map((row) => row.pool), [ "10.10.1.0/24" ]);

	relayed.router = "10.10.0.1";

	const result = model.applyTabs("dhcp4", config, tabs);
	const subnet = result.config.Dhcp4.subnet4[1];

	assert.equal(result.errors, undefined);
	assert.equal("interface" in subnet, false);
	assert.deepEqual(subnet.pools, [ { pool: "10.10.1.0/24" } ]);
	assert.deepEqual(subnet.relay, { "ip-addresses": [ "10.10.0.1" ] });
	assert.deepEqual(subnet["option-data"], [ { name: "routers", data: "10.10.0.1" } ]);
});

test("pool mistakes that Kea rejects are caught before saving", () => {
	const config = load("kea-dhcp4-rich.conf");
	const withPool = (value) => (tabs) => {
		tabFor(tabs, "br-lan").pools[1].pool = value;
	};

	assert.match(errorsOf("dhcp4", config, withPool("192.168.1.250"))[0], /not an address range/);
	assert.match(errorsOf("dhcp4", config, withPool("192.168.1.220 - 192.168.1.200"))[0], /ends before it starts/);
	assert.match(errorsOf("dhcp4", config, withPool("10.0.0.1 - 10.0.0.9"))[0], /outside the subnet/);
	assert.match(errorsOf("dhcp4", config, withPool("192.168.1.140 - 192.168.1.210"))[0], /overlap/);
	assert.equal(roundTrip("dhcp4", config, withPool("192.168.1.192/28")).errors, undefined);
});

test("dhcp6: prefix delegation pools are rows that keep their extra keys", () => {
	const config = load("kea-dhcp6-rich.conf");
	const tabs = model.buildTabs("dhcp6", config, INTERFACES);
	const lan = tabFor(tabs, "br-lan");

	assert.equal(lan.pdPools.length, 2);
	assert.deepEqual([ lan.pdPools[0].prefix, lan.pdPools[0].prefixLen, lan.pdPools[0].delegatedLen ],
		[ "fd00:1:0:100::", "56", "64" ]);

	lan.pdPools[0].delegatedLen = "60";

	const result = model.applyTabs("dhcp6", config, tabs);

	assert.deepEqual(diffPaths(config, result.config), [ "/Dhcp6/subnet6/0/pd-pools/0/delegated-len" ]);
	assert.equal(result.config.Dhcp6.subnet6[0]["pd-pools"][0]["excluded-prefix-len"], 72);
});

test("dhcp6: prefix delegation mistakes are caught", () => {
	const config = load("kea-dhcp6-rich.conf");
	const withPd = (changes) => (tabs) => {
		Object.assign(tabFor(tabs, "br-lan").pdPools[0], changes);
	};

	assert.match(errorsOf("dhcp6", config, withPd({ prefix: "" }))[0], /not an IPv6 address/);
	assert.match(errorsOf("dhcp6", config, withPd({ prefixLen: "abc" }))[0], /must be numbers/);
	assert.match(errorsOf("dhcp6", config, withPd({ delegatedLen: "48" }))[0], /must not be shorter/);
});

/* ---- options ----------------------------------------------------------- */

test("options without a field of their own are rows", () => {
	const config = load("kea-dhcp4-rich.conf");
	const tabs = model.buildTabs("dhcp4", config, INTERFACES);
	const lan = tabFor(tabs, "br-lan");

	/* routers, domain-name-servers and option 15 have fields; ntp-servers has not. */
	assert.deepEqual(lan.options.map((row) => [ row.name, row.data ]), [ [ "ntp-servers", "192.168.1.1" ] ]);

	lan.options[0].data = "192.168.1.2";

	const added = model.newOption();
	const byCode = model.newOption();

	added.name = "log-servers";
	added.data = "192.168.1.3";
	byCode.name = "42";
	byCode.data = "192.168.1.4";
	lan.options.push(added, byCode, model.newOption());

	const result = model.applyTabs("dhcp4", config, tabs);
	const options = result.config.Dhcp4.subnet4[0]["option-data"];

	assert.deepEqual(diffPaths(config, result.config), [
		"/Dhcp4/subnet4/0/option-data/2/data",
		"/Dhcp4/subnet4/0/option-data/4",
		"/Dhcp4/subnet4/0/option-data/5"
	]);
	assert.deepEqual(options[4], { name: "log-servers", data: "192.168.1.3" });
	assert.deepEqual(options[5], { code: 42, data: "192.168.1.4" });
});

test("deleting an option row removes that option only", () => {
	const config = load("kea-dhcp4-rich.conf");
	const result = roundTrip("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").options = [];
	});
	const names = result.config.Dhcp4.subnet4[0]["option-data"].map((option) => option.name || option.code);

	assert.deepEqual(names, [ "routers", "domain-name-servers", 15 ]);
});

test("an option row needs a name or a code", () => {
	const config = load("kea-dhcp4-rich.conf");
	const errors = errorsOf("dhcp4", config, (tabs) => {
		const row = model.newOption();

		row.data = "1";
		tabFor(tabs, "br-lan").options.push(row);
	});

	assert.match(errors[0], /Other Options: an option needs a name or a numeric code/);
});

/* ---- global settings --------------------------------------------------- */

test("global timers, lease file cleanup and options are edited in place", () => {
	const config = load("kea-dhcp4-rich.conf");
	const global = model.buildGlobal("dhcp4", config);

	assert.equal(global.renewTimer, "900");
	assert.equal(global.validLifetime, "3600");
	assert.equal(global.lfcInterval, "3600");
	assert.equal(global.leaseType, "memfile");
	assert.deepEqual(global.options.map((row) => [ row.name, row.data ]),
		[ [ "domain-name-servers", "192.168.1.1" ] ]);

	const result = roundTrip("dhcp4", config, (tabs, settings) => {
		settings.renewTimer = "600";
		settings.rebindTimer = "";
		settings.lfcInterval = "7200";
		settings.options[0].data = "192.168.1.1, 9.9.9.9";
	});

	assert.deepEqual(diffPaths(config, result.config).sort(), [
		"/Dhcp4/lease-database/lfc-interval",
		"/Dhcp4/option-data/0/data",
		"/Dhcp4/rebind-timer",
		"/Dhcp4/renew-timer"
	]);
	assert.equal(result.config.Dhcp4["renew-timer"], 600);
	assert.equal("rebind-timer" in result.config.Dhcp4, false);
});

test("a lease file cleanup interval creates the lease database entry if needed", () => {
	const result = roundTrip("dhcp4", { Dhcp4: {} }, (tabs, settings) => {
		settings.lfcInterval = "3600";
	});

	assert.deepEqual(result.config, { Dhcp4: { "lease-database": { type: "memfile", "lfc-interval": 3600 } } });
	assert.match(errorsOf("dhcp4", { Dhcp4: {} }, (tabs, settings) => {
		settings.validLifetime = "soon";
	})[0], /Global settings: Valid Lifetime: not a whole number/);
});

/* ---- reservations ------------------------------------------------------ */

/*
 * The loggers of the files shipped with Kea: one logger that writes to a
 * file, with options that only matter for a file.
 */
function stockLoggers() {
	return {
		Dhcp4: {
			"valid-lifetime": 4000,
			loggers: [ {
				name: "kea-dhcp4",
				"output-options": [ { output: "kea-dhcp4.log", maxsize: 1048576, maxver: 8 } ],
				severity: "INFO",
				debuglevel: 0
			} ]
		}
	};
}

test("the log output of the loggers is one field", () => {
	assert.equal(model.buildGlobal("dhcp4", stockLoggers()).logOutput, "kea-dhcp4.log");
	assert.equal(model.buildGlobal("dhcp4", load("kea-dhcp4-rich.conf")).logOutput, "syslog");
	assert.equal(model.buildGlobal("dhcp4", { Dhcp4: {} }).logOutput, "",
		"no logger names an output: Kea prints");
	assert.equal(model.buildGlobal("dhcp4", { Dhcp4: { loggers: [ { name: "kea-dhcp4" } ] } }).logOutput, "");
	assert.equal(model.buildGlobal("dhcp4", { Dhcp4: { loggers: [
		{ name: "kea-dhcp4", "output-options": [ { output: "syslog" } ] },
		{ name: "kea-dhcp4.leases", output_options: [ { output: "leases.log" } ] }
	] } }).logOutput, model.MIXED_OUTPUTS, "the older spelling of the list is read as well");
});

/* ---- client names in DNS ---------------------------------------------- */

const DNS_ENTRY = {
	library: "/usr/lib/kea/hooks/libdhcp_run_script.so",
	parameters: { name: "/usr/share/kea/scripts/kea-dnsmasq-hosts", sync: false }
};
const HA_HOOKS = [
	{ library: "/usr/lib/kea/hooks/libdhcp_lease_cmds.so" },
	{ library: "/usr/lib/kea/hooks/libdhcp_ha.so", parameters: { "high-availability": [ { mode: "hot-standby" } ] } }
];

test("the switch for client names in DNS reads the hook entry of the file", () => {
	assert.deepEqual(model.buildGlobal("dhcp4", { Dhcp4: {} }).dnsNamesState, { state: "off" });
	assert.equal(model.buildGlobal("dhcp4", { Dhcp4: {} }).dnsNames, false);

	const on = model.buildGlobal("dhcp6", { Dhcp6: { "hooks-libraries": [ ...HA_HOOKS, DNS_ENTRY ] } });

	assert.deepEqual(on.dnsNamesState, { state: "on" });
	assert.equal(on.dnsNames, true);

	assert.equal(model.buildGlobal("dhcp4", { Dhcp4: { "hooks-libraries": [
		{ library: "libdhcp_run_script.so", parameters: { name: "/usr/share/kea/scripts/kea-dnsmasq-hosts" } }
	] } }).dnsNames, true, "a library given by its name alone");

	assert.deepEqual(model.buildGlobal("dhcp4", { Dhcp4: { "hooks-libraries": [
		{ library: "/usr/lib/kea/hooks/libdhcp_run_script.so", parameters: { name: "/etc/kea/my-script" } }
	] } }).dnsNamesState, { state: "other", script: "/etc/kea/my-script" });
});

test("switching client names on adds the one entry, after the others", () => {
	const config = { Dhcp4: { "hooks-libraries": HA_HOOKS } };
	const result = roundTrip("dhcp4", config, (tabs, settings) => {
		settings.dnsNames = true;
	});

	assert.deepEqual(result.config.Dhcp4["hooks-libraries"], [ ...HA_HOOKS, DNS_ENTRY ]);
	assert.deepEqual(diffPaths(config, result.config), [ "/Dhcp4/hooks-libraries/2" ]);

	const bare = roundTrip("dhcp6", { Dhcp6: {} }, (tabs, settings) => {
		settings.dnsNames = true;
		settings.hooksDir = "/opt/kea/hooks";
	});

	assert.deepEqual(bare.config.Dhcp6["hooks-libraries"], [
		{ library: "/opt/kea/hooks/libdhcp_run_script.so", parameters: DNS_ENTRY.parameters }
	], "the library is put in the hooks directory the backend names");
});

test("switching client names off removes that entry only", () => {
	const config = { Dhcp4: { "hooks-libraries": [ HA_HOOKS[0], DNS_ENTRY, HA_HOOKS[1] ] } };
	const result = roundTrip("dhcp4", config, (tabs, settings) => {
		settings.dnsNames = false;
	});

	assert.deepEqual(result.config.Dhcp4["hooks-libraries"], HA_HOOKS);

	const alone = roundTrip("dhcp4", { Dhcp4: { "hooks-libraries": [ DNS_ENTRY ] } }, (tabs, settings) => {
		settings.dnsNames = false;
	});

	assert.equal("hooks-libraries" in alone.config.Dhcp4, false, "an empty list goes");
});

test("the switch leaves the file alone when it was not touched, or when another script runs", () => {
	const config = { Dhcp4: { "hooks-libraries": [ DNS_ENTRY ] } };

	assert.deepEqual(roundTrip("dhcp4", config, () => {}).config, config);

	const other = { Dhcp4: { "hooks-libraries": [
		{ library: "/usr/lib/kea/hooks/libdhcp_run_script.so", parameters: { name: "/etc/kea/my-script" } }
	] } };
	const result = roundTrip("dhcp4", other, (tabs, settings) => {
		settings.dnsNames = true;
	});

	assert.deepEqual(result.config, other);
});

test("choosing the system log changes the output and nothing else", () => {
	const config = stockLoggers();
	const result = roundTrip("dhcp4", config, (tabs, settings) => {
		settings.logOutput = "syslog";
	});

	assert.deepEqual(diffPaths(config, result.config), [ "/Dhcp4/loggers/0/output-options/0/output" ]);
	assert.equal(result.config.Dhcp4.loggers[0]["output-options"][0].output, "syslog");
	assert.equal(config.Dhcp4.loggers[0]["output-options"][0].output, "kea-dhcp4.log",
		"the configuration that was loaded is not touched");
});

test("every logger is pointed at the chosen output", () => {
	const config = { Dhcp6: { loggers: [
		{ name: "kea-dhcp6", "output-options": [ { output: "kea-dhcp6.log" }, { output: "stdout" } ] },
		{ name: "kea-dhcp6.leases", output_options: [ { output: "leases.log", flush: true } ] }
	] } };
	const result = roundTrip("dhcp6", config, (tabs, settings) => {
		assert.equal(settings.logOutput, model.MIXED_OUTPUTS);
		settings.logOutput = "stdout";
	});

	assert.deepEqual(result.config.Dhcp6.loggers, [
		{ name: "kea-dhcp6", "output-options": [ { output: "stdout" }, { output: "stdout" } ] },
		{ name: "kea-dhcp6.leases", output_options: [ { output: "stdout", flush: true } ] }
	]);
});

test("without an output to change, the form adds one", () => {
	const none = roundTrip("dhcp6", { Dhcp6: {} }, (tabs, settings) => {
		settings.logOutput = "syslog";
	});

	assert.deepEqual(none.config.Dhcp6.loggers, [
		{ name: "kea-dhcp6", "output-options": [ { output: "syslog" } ], severity: "INFO" }
	]);

	const bare = roundTrip("dhcp4", { Dhcp4: { loggers: [ { name: "kea-dhcp4", severity: "DEBUG" } ] } },
		(tabs, settings) => {
			settings.logOutput = "syslog";
		});

	assert.deepEqual(bare.config.Dhcp4.loggers, [
		{ name: "kea-dhcp4", severity: "DEBUG", "output-options": [ { output: "syslog" } ] }
	]);
});

test("the loggers stay as they are unless the field was changed to an output the form offers", () => {
	const config = stockLoggers();

	assert.deepEqual(model.LOG_OUTPUTS, [ "syslog", "stdout" ]);
	assert.ok(model.deepEqual(roundTrip("dhcp4", config, (tabs, settings) => {
		settings.renewTimer = "600";
	}).config.Dhcp4.loggers, config.Dhcp4.loggers));

	/* A value the form does not offer is never written, whatever sets it. */
	for (const value of [ "/tmp/kea.log", "", model.MIXED_OUTPUTS ]) {
		const result = roundTrip("dhcp4", config, (tabs, settings) => {
			settings.logOutput = value;
		});

		assert.ok(model.deepEqual(result.config, config), JSON.stringify(value));
	}
});

test("dhcp4: reservations keyed by client-id and flex-id load and save intact", () => {
	const config = load("kea-dhcp4-rich.conf");
	const tabs = model.buildTabs("dhcp4", config, INTERFACES);
	const rows = tabFor(tabs, "br-lan").reservations;

	assert.deepEqual(rows.map((row) => row.type), [ "hw-address", "client-id", "flex-id" ]);
	assert.equal(rows[1].identity, "01:02:00:00:00:00:02");

	rows[1].hostname = "tablet";

	const result = model.applyTabs("dhcp4", config, tabs);

	assert.deepEqual(diffPaths(config, result.config),
		[ "/Dhcp4/subnet4/0/reservations/1/hostname" ]);
	assert.deepEqual(result.config.Dhcp4.subnet4[0].reservations[1]["option-data"],
		[ { name: "domain-name-servers", data: "9.9.9.9" } ]);
});

test("an untouched reservation is written back exactly as it was", () => {
	const odd = {
		hostname: "",
		"circuit-id": "'port-7'",
		"ip-address": "192.168.1.20",
		"client-classes": [ "printers" ]
	};
	const odd6 = { duid: "00:01:02:03", "ip-addresses": [], prefixes: [ "fd00:9::/64" ], hostname: "" };
	const config4 = { Dhcp4: { subnet4: [ { id: 1, subnet: "192.168.1.0/24", reservations: [ odd, { "ip-address": "192.168.1.21" } ] } ] } };
	const config6 = { Dhcp6: { subnet6: [ { id: 1, subnet: "fd00:1::/64", "interface": "br-lan", reservations: [ odd6 ] } ] } };

	/* Edit a different row so the reservation list is rewritten. */
	const result4 = roundTrip("dhcp4", config4, (tabs) => {
		const row = model.newReservation("dhcp4");

		row.identity = "02:00:00:00:00:09";
		row.address = "192.168.1.22";
		tabFor(tabs, "br-lan").reservations.push(row);
	});
	const result6 = roundTrip("dhcp6", config6, (tabs) => {
		const row = model.newReservation("dhcp6");

		row.identity = "00:01:02:04";
		row.addresses = "fd00:1::22";
		tabFor(tabs, "br-lan").reservations.push(row);
	});

	assert.deepEqual(result4.config.Dhcp4.subnet4[0].reservations.slice(0, 2),
		config4.Dhcp4.subnet4[0].reservations);
	assert.deepEqual(result4.config.Dhcp4.subnet4[0].reservations[2],
		{ "hw-address": "02:00:00:00:00:09", "ip-address": "192.168.1.22" });
	assert.deepEqual(result6.config.Dhcp6.subnet6[0].reservations[0], odd6);
	assert.deepEqual(result6.config.Dhcp6.subnet6[0].reservations[1],
		{ duid: "00:01:02:04", "ip-addresses": [ "fd00:1::22" ] });
});

test("dhcp4: changing the identifier type replaces the old identifier key", () => {
	const config = load("kea-dhcp4-rich.conf");
	const result = roundTrip("dhcp4", config, (tabs) => {
		const row = tabFor(tabs, "br-lan").reservations[2];

		row.type = "hw-address";
		row.identity = "02:00:00:00:00:03";
	});
	const reservation = result.config.Dhcp4.subnet4[0].reservations[2];

	assert.equal("flex-id" in reservation, false);
	assert.equal(reservation["hw-address"], "02:00:00:00:00:03");
	assert.equal(reservation["next-server"], "192.168.1.5");
	assert.equal(reservation["boot-file-name"], "pxe.bin");
});

test("dhcp4: a disabled reservation moves to user-context and back unchanged", () => {
	const config = load("kea-dhcp4-rich.conf");
	const disabled = roundTrip("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").reservations[1].enabled = false;
	}).config;
	const subnet = disabled.Dhcp4.subnet4[0];

	assert.equal(subnet.reservations.length, 2);
	assert.deepEqual(subnet["user-context"], {
		site: "home",
		"luci-app-kea": {
			"disabled-reservations": [ config.Dhcp4.subnet4[0].reservations[1] ]
		}
	});

	/* Reloading shows the row as disabled, with every field still there. */
	const tabs = model.buildTabs("dhcp4", disabled, INTERFACES);
	const row = tabFor(tabs, "br-lan").reservations.find((candidate) => !candidate.enabled);

	assert.equal(row.type, "client-id");
	assert.equal(row.address, "192.168.1.11");

	row.enabled = true;

	const restored = model.applyTabs("dhcp4", disabled, tabs).config.Dhcp4.subnet4[0];

	assert.deepEqual(restored["user-context"], { site: "home" });
	assert.deepEqual(new Set(restored.reservations), new Set(config.Dhcp4.subnet4[0].reservations));
});

test("a reservation needs an identifier; an address is optional, as in Kea", () => {
	const config = load("kea-dhcp4-rich.conf");
	const add = (changes) => (tabs) => {
		tabFor(tabs, "br-lan").reservations.push(Object.assign(model.newReservation("dhcp4"), changes));
	};

	assert.match(errorsOf("dhcp4", config, add({ hostname: "later" }))[0], /an identifier is required/);

	const nameOnly = roundTrip("dhcp4", config, add({ identity: "02:00:00:00:00:77", hostname: "pc" }));

	assert.deepEqual(nameOnly.config.Dhcp4.subnet4[0].reservations[3],
		{ "hw-address": "02:00:00:00:00:77", hostname: "pc" });

	/* Switched off, an incomplete reservation is stored as it is. */
	const stored = roundTrip("dhcp4", config, add({ enabled: false, hostname: "later" })).config.Dhcp4.subnet4[0];

	assert.deepEqual(stored["user-context"]["luci-app-kea"]["disabled-reservations"], [ { hostname: "later" } ]);
});

test("reservation mistakes that Kea rejects are caught before saving", () => {
	const config = load("kea-dhcp4-rich.conf");
	const add = (changes) => (tabs) => {
		tabFor(tabs, "br-lan").reservations.push(Object.assign(model.newReservation("dhcp4"), changes));
	};
	const first = (changes) => errorsOf("dhcp4", config, add(changes))[0];

	assert.match(first({ identity: "02-00-00-00-00-77", address: "192.168.1.77" }), /not a MAC address/);
	assert.match(first({ identity: "02:00:00:00:00:77", address: "192.168.1.300" }), /not an IPv4 address/);
	assert.match(first({ identity: "02:00:00:00:00:77", address: "10.9.9.9" }), /outside the subnet/);
	assert.match(first({ type: "client-id", identity: "laptop", address: "192.168.1.77" }), /not a client ID/);
	assert.match(first({ type: "circuit-id", identity: "port7", address: "192.168.1.77" }), /single quotes/);
	assert.match(first({ type: "duid", identity: "00", address: "192.168.1.77" }), /at least three octets/);
	assert.match(first({ identity: "02:00:00:00:00:01", address: "192.168.1.77" }), /more than one reservation: 02:00:00:00:00:01/);
	assert.match(first({ identity: "02:00:00:00:00:77", address: "192.168.1.10" }), /more than one reservation: 192\.168\.1\.10/);

	for (const good of [
		{ type: "client-id", identity: "0102030405", address: "192.168.1.77" },
		{ type: "circuit-id", identity: "'port 7'", address: "192.168.1.77" },
		{ type: "flex-id", identity: "01:02", address: "192.168.1.77" }
	])
		assert.equal(roundTrip("dhcp4", config, add(good)).errors, undefined, JSON.stringify(good));
});

test("values the user did not touch are not checked", () => {
	/* Kea would reject this file, but that is not for the editor to say
	 * while the user edits something else. */
	const config = {
		Dhcp4: {
			subnet4: [ {
				id: 1,
				subnet: "192.168.1.0/24",
				"interface": "br-lan",
				pools: [ { pool: "10.0.0.1 - 10.0.0.9" } ],
				reservations: [ { "hw-address": "bogus", "ip-address": "10.9.9.9" } ]
			} ]
		}
	};
	const result = roundTrip("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").router = "192.168.1.1";
	});

	assert.equal(result.errors, undefined);

	/* Changing the subnet puts every pool and reservation to the test. */
	const errors = errorsOf("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").subnet = "192.168.2.0/24";
	});

	assert.equal(errors.some((message) => /Address Pools: .*outside the subnet/.test(message)), true);
	assert.equal(errors.some((message) => /not a MAC address/.test(message)), true);
});

test("dhcp4: deleting a reservation row removes it; a blank new row is ignored", () => {
	const config = load("kea-dhcp4-rich.conf");
	const result = roundTrip("dhcp4", config, (tabs) => {
		const rows = tabFor(tabs, "br-lan").reservations;

		rows.splice(0, 1);
		rows.push(model.newReservation("dhcp4"));
	});

	assert.deepEqual(result.config.Dhcp4.subnet4[0].reservations,
		config.Dhcp4.subnet4[0].reservations.slice(1));
});

test("dhcp6: address and prefix lists are edited without touching other fields", () => {
	const config = load("kea-dhcp6-rich.conf");
	const tabs = model.buildTabs("dhcp6", config, INTERFACES);
	const rows = tabFor(tabs, "br-lan").reservations;

	assert.deepEqual(rows.map((row) => row.type), [ "duid", "hw-address", "flex-id" ]);
	assert.equal(rows[1].addresses, "fd00:1::11, fd00:1::12");
	assert.equal(rows[1].prefixes, "fd00:1:0:300::/64");

	rows[1].addresses = "fd00:1::11";
	rows[1].prefixes = "";

	const result = model.applyTabs("dhcp6", config, tabs);
	const reservation = result.config.Dhcp6.subnet6[0].reservations[1];

	assert.deepEqual(reservation, {
		"hw-address": "02:00:00:00:00:02",
		"ip-addresses": [ "fd00:1::11" ],
		"option-data": [ { name: "dns-servers", data: "fd00:1::53" } ]
	});
});

test("dhcp6: addresses and prefixes of a reservation are checked", () => {
	const config = load("kea-dhcp6-rich.conf");
	const edit = (changes) => (tabs) => {
		Object.assign(tabFor(tabs, "br-lan").reservations[0], changes);
	};

	assert.match(errorsOf("dhcp6", config, edit({ addresses: "fd00:9::1" }))[0], /outside the subnet/);
	assert.match(errorsOf("dhcp6", config, edit({ addresses: "nope" }))[0], /not an IPv6 address/);
	assert.match(errorsOf("dhcp6", config, edit({ prefixes: "fd00:1:0:200::" }))[0], /not an IPv6 prefix/);
	assert.equal(roundTrip("dhcp6", config, edit({ addresses: "FD00:1::AB, fd00:1:0:0:1::2" })).errors, undefined);
});

/* ---- moving a reservation to another subnet ----------------------------- */

/* The LAN of the fixture with one more subnet, on the guest interface. */
function withGuest(reservations, disabled) {
	const config = load("kea-dhcp4-rich.conf");
	const guest = { id: 9, subnet: "192.168.50.0/24", "interface": "br-guest", reservations: reservations || [] };

	if (disabled)
		guest["user-context"] = { "luci-app-kea": { "disabled-reservations": disabled } };

	config.Dhcp4.subnet4.push(guest);

	return config;
}

/* Type an address into a row of the LAN tab and ask where it belongs. */
function typeAddress(config, index, address) {
	const tabs = model.buildTabs("dhcp4", config, INTERFACES);
	const lan = tabFor(tabs, "br-lan");
	const row = lan.reservations[index];

	row.address = address;

	return { tabs, lan, row, guest: tabs.find((tab) => tab.device === "br-guest"),
		move: model.reservationMove("dhcp4", tabs, lan, row) };
}

test("an address of another subnet names the tab the reservation belongs to", () => {
	const config = withGuest();
	const target = (address) => {
		const move = typeAddress(config, 0, address).move;

		return move && move.target.subnet;
	};

	assert.equal(target("192.168.50.10"), "192.168.50.0/24");
	assert.equal(target("10.10.3.4"), "10.10.0.0/16");
	assert.equal(target("10.20.0.60"), "10.20.0.0/24", "a subnet of a shared network");

	/* Its own subnet, no subnet at all, and what is not one address. */
	assert.equal(target("192.168.1.77"), null);
	assert.equal(target("172.16.0.1"), null);
	assert.equal(target("192.168.50."), null);
	assert.equal(target("192.168.50.10, 192.168.50.11"), null);
	assert.equal(target(""), null);

	const { tabs, lan, row, guest } = typeAddress(config, 0, "192.168.50.10");

	guest.removed = true;
	assert.equal(model.reservationMove("dhcp4", tabs, lan, row), null, "a subnet about to be removed");
	guest.removed = false;
	guest.subnet = "";
	assert.equal(model.reservationMove("dhcp4", tabs, lan, row), null, "an interface without a subnet");
});

test("of overlapping subnets the smallest takes the reservation", () => {
	const config = withGuest();

	config.Dhcp4.subnet4.push({ id: 10, subnet: "10.10.3.0/24" });
	assert.equal(typeAddress(config, 0, "10.10.3.4").move.target.subnet, "10.10.3.0/24");
	assert.equal(typeAddress(config, 0, "10.10.4.4").move.target.subnet, "10.10.0.0/16");
});

test("a moved reservation keeps everything but its address", () => {
	const config = withGuest([ { "hw-address": "02:00:00:00:00:99", "ip-address": "192.168.50.9" } ]);
	const { tabs, lan, row, move } = typeAddress(config, 2, "192.168.50.12");

	assert.equal(move.client, null);
	assert.equal(move.holder, null);
	model.moveReservation("dhcp4", lan, row, move.target);

	const expected = model.clone(config);
	const moved = expected.Dhcp4.subnet4[0].reservations.pop();

	moved["ip-address"] = "192.168.50.12";
	expected.Dhcp4.subnet4[2].reservations.push(moved);

	const result = model.applyTabs("dhcp4", config, tabs);

	assert.equal(result.errors, undefined);
	assert.equal(model.serialize(result.config), model.serialize(expected), "the order of the keys as well");
});

test("a disabled reservation stays disabled when it is moved", () => {
	const config = withGuest();
	const { tabs, lan, row, move } = typeAddress(config, 0, "192.168.50.10");

	row.enabled = false;
	model.moveReservation("dhcp4", lan, row, move.target);

	const guest = model.applyTabs("dhcp4", config, tabs).config.Dhcp4.subnet4[2];

	assert.deepEqual(guest.reservations, []);
	assert.deepEqual(guest["user-context"]["luci-app-kea"]["disabled-reservations"],
		[ { "hw-address": "02:00:00:00:00:01", "ip-address": "192.168.50.10", hostname: "nas" } ]);
});

test("a new reservation can be moved before it was ever saved", () => {
	const config = withGuest();
	const tabs = model.buildTabs("dhcp4", config, INTERFACES);
	const lan = tabFor(tabs, "br-lan");
	const row = Object.assign(model.newReservation("dhcp4"), { address: "192.168.50.20" });

	lan.reservations.push(row);

	const move = model.reservationMove("dhcp4", tabs, lan, row);

	assert.equal(move.before, null);
	model.moveReservation("dhcp4", lan, row, move.target);
	row.identity = "02:00:00:00:00:20";

	const result = model.applyTabs("dhcp4", config, tabs).config.Dhcp4;

	assert.deepEqual(result.subnet4[0], config.Dhcp4.subnet4[0]);
	assert.deepEqual(result.subnet4[2].reservations,
		[ { "hw-address": "02:00:00:00:00:20", "ip-address": "192.168.50.20" } ]);
});

test("the old address of a moved reservation is wrong in its new subnet", () => {
	const config = withGuest();
	const { tabs, lan, row, guest, move } = typeAddress(config, 0, "192.168.50.10");

	assert.equal(move.before, "192.168.1.10");
	model.moveReservation("dhcp4", lan, row, move.target);
	row.address = "192.168.1.10";
	assert.match(model.applyTabs("dhcp4", config, tabs).errors[0], /outside the subnet: 192\.168\.1\.10/);

	/* It can go back, and the file then holds what it held before. */
	const back = model.reservationMove("dhcp4", tabs, guest, row);

	assert.equal(back.target, lan);
	assert.equal(back.before, null);
	model.moveReservation("dhcp4", guest, row, lan);

	const subnets = model.applyTabs("dhcp4", config, tabs).config.Dhcp4.subnet4;
	const byAddress = (a, b) => a["ip-address"].localeCompare(b["ip-address"]);

	assert.deepEqual(subnets[0].reservations.sort(byAddress), config.Dhcp4.subnet4[0].reservations);
	assert.deepEqual(subnets[2], config.Dhcp4.subnet4[2]);
});

test("a client that the other subnet already has is found, enabled or not", () => {
	const same = { "hw-address": "02:00:00:00:00:01", "ip-address": "192.168.50.44" };
	const clientOf = (config, index) => typeAddress(config, index, "192.168.50.10").move.client;

	assert.equal(clientOf(withGuest([ same ]), 0).address, "192.168.50.44");
	assert.equal(clientOf(withGuest([], [ same ]), 0).enabled, false);
	assert.equal(clientOf(withGuest([ same ]), 1), null, "another client");

	/* The same octets, written in another way; quoted text is what it says. */
	assert.ok(clientOf(withGuest([ { "client-id": "01020000000002", "ip-address": "192.168.50.45" } ]), 1));
	assert.ok(clientOf(withGuest([ { "flex-id": "'printer-1'" } ]), 2));
	assert.equal(clientOf(withGuest([ { "flex-id": "'Printer-1'" } ]), 2), null);

	/* The same octets as another type of identifier are another client. */
	assert.equal(clientOf(withGuest([ { duid: "01:02:00:00:00:00:02" } ]), 1), null);
});

test("an address that the other subnet reserves for another client is found", () => {
	const other = { "hw-address": "02:00:00:00:00:99", "ip-address": "192.168.50.10" };
	const enabled = typeAddress(withGuest([ other ]), 0, "192.168.50.10");

	assert.equal(enabled.move.client, null);
	assert.equal(enabled.move.holder.identity, "02:00:00:00:00:99");

	/* Kea sees neither a disabled holder nor a disabled row. */
	assert.equal(typeAddress(withGuest([], [ other ]), 0, "192.168.50.10").move.holder, null);
	enabled.row.enabled = false;
	assert.equal(model.reservationMove("dhcp4", enabled.tabs, enabled.lan, enabled.row).holder, null);

	/* A row without an identifier yet. */
	enabled.row.enabled = true;
	enabled.row.identity = "";
	assert.ok(model.reservationMove("dhcp4", enabled.tabs, enabled.lan, enabled.row).holder);
});

test("dhcp6: a reservation moves when one subnet holds all its addresses", () => {
	const config = load("kea-dhcp6-rich.conf");

	config.Dhcp6.subnet6.push({ id: 5, subnet: "fd00:5::/64", "interface": "br-guest",
		reservations: [ { duid: "00:03:00:01:02:00:00:00:00:09", "ip-addresses": [ "fd00:5::9" ] } ] });

	const tabs = model.buildTabs("dhcp6", config, INTERFACES);
	const lan = tabFor(tabs, "br-lan");
	const row = lan.reservations[1];
	const moveOf = (addresses) => {
		row.addresses = addresses;

		return model.reservationMove("dhcp6", tabs, lan, row);
	};

	assert.equal(moveOf("fd00:1::11, fd00:5::12"), null, "addresses of two subnets");
	assert.equal(moveOf("fd00:9::11"), null);
	assert.equal(moveOf("fd00:5::11, FD00:5:0:0::9").holder.addresses, "fd00:5::9", "written in another way");

	const move = moveOf("fd00:5::11, fd00:5::12");

	assert.equal(move.holder, null);
	assert.equal(move.before, "fd00:1::11, fd00:1::12");
	model.moveReservation("dhcp6", lan, row, move.target);

	const expected = model.clone(config);
	const moved = expected.Dhcp6.subnet6[0].reservations.splice(1, 1)[0];

	moved["ip-addresses"] = [ "fd00:5::11", "fd00:5::12" ];
	expected.Dhcp6.subnet6[1].reservations.push(moved);
	assert.deepEqual(model.applyTabs("dhcp6", config, tabs).config, expected);
});

/* ---- single-field checks ----------------------------------------------- */

test("field checks used for marking inputs", () => {
	const tab = { subnet: "192.168.1.0/24", device: "br-lan", router: "", dnsServers: "", renewTimer: "" };
	const check = (field, value) => model.fieldError("dhcp4", Object.assign({}, tab, { [field]: value }), field);

	assert.equal(check("subnet", "192.168.1.0/24"), null);
	assert.match(check("subnet", "192.168.1.0"), /not an IPv4 subnet/);
	assert.match(check("subnet", "192.168.1.0/33"), /not an IPv4 subnet/);
	assert.match(check("subnet", ""), /required/);
	assert.equal(check("device", "br-lan.10"), null);
	assert.match(check("device", "br lan"), /not a network device name/);
	assert.equal(check("router", "192.168.1.1, 192.168.1.2"), null);
	assert.match(check("router", "192.168.1.1, gateway"), /not an IPv4 address: gateway/);
	assert.match(check("renewTimer", "1h"), /whole number/);
	assert.equal(model.fieldError("dhcp6", { dnsServers: "fd00::1, 2001:db8::53" }, "dnsServers"), null);
	assert.match(model.fieldError("dhcp6", { dnsServers: "192.168.1.1" }, "dnsServers"), /not an IPv6 address/);
	assert.match(model.fieldError("dhcp6", { subnet: "fd00:1::/129" }, "subnet"), /not an IPv6 subnet/);
	assert.equal(model.poolError("dhcp6", { subnet: "fd00:1::/64" }, { pool: "fd00:1::1000/116" }), null);
	assert.match(model.poolError("dhcp6", { subnet: "fd00:1::/64" }, { pool: "fd00:2::1 - fd00:2::9" }), /outside the subnet/);
	assert.equal(model.poolError("dhcp4", tab, { pool: "" }), null);
	assert.equal(model.label("router"), "Gateway");
});

/* ---- subnets ----------------------------------------------------------- */

test("a new subnet gets an ID that no subnet or shared network uses", () => {
	const config = load("kea-dhcp4-rich.conf");
	const result = roundTrip("dhcp4", config, (tabs) => {
		const guest = tabFor(tabs, "br-guest");
		const pool = model.newPool();

		pool.pool = "192.168.50.100 - 192.168.50.199";
		guest.subnet = "192.168.50.0/24";
		guest.pools.push(pool);
		guest.router = "192.168.50.1";
		guest.enabled = true;
	});
	const subnets = result.config.Dhcp4.subnet4;

	/* 3 and 5 are top-level subnets, 7 is inside a shared network. */
	assert.deepEqual(subnets[2], {
		id: 1,
		subnet: "192.168.50.0/24",
		"interface": "br-guest",
		pools: [ { pool: "192.168.50.100 - 192.168.50.199" } ],
		"option-data": [ { name: "routers", data: "192.168.50.1" } ]
	});
	assert.deepEqual(subnets.slice(0, 2), config.Dhcp4.subnet4);
	assert.deepEqual(result.config.Dhcp4["interfaces-config"].interfaces, [ "br-lan", "br-guest/192.168.50.1" ]);
});

test("new subnet IDs skip the IDs already taken", () => {
	const config = {
		Dhcp4: {
			subnet4: [ { id: 1, subnet: "10.0.0.0/24", "interface": "eth9" } ],
			"shared-networks": [ { name: "n", subnet4: [ { id: 2, subnet: "10.0.1.0/24" } ] } ]
		}
	};
	const result = roundTrip("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").subnet = "192.168.1.0/24";
		tabFor(tabs, "br-guest").subnet = "192.168.50.0/24";
	});

	assert.deepEqual(result.config.Dhcp4.subnet4.map((subnet) => subnet.id), [ 1, 3, 4 ]);
});

test("an untouched interface tab does not create a subnet", () => {
	const config = { Dhcp4: {} };

	assert.deepEqual(roundTrip("dhcp4", config).config, config);
});

test("a removed tab drops its subnet and stops listening on its device", () => {
	const config = load("kea-dhcp4-rich.conf");
	const result = roundTrip("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").removed = true;
	});

	assert.deepEqual(result.config.Dhcp4.subnet4, [ config.Dhcp4.subnet4[1] ]);
	assert.deepEqual(result.config.Dhcp4["interfaces-config"].interfaces, []);
	assert.deepEqual(result.config.Dhcp4["shared-networks"], config.Dhcp4["shared-networks"]);
});

test("required fields are reported per tab, with the field name", () => {
	const config = load("kea-dhcp4-rich.conf");

	assert.equal(errorsOf("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").subnet = "";
	})[0], "lan (br-lan): Subnet: a subnet is required");

	assert.equal(errorsOf("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").renewTimer = "soon";
	})[0], "lan (br-lan): Renew Timer: not a whole number of seconds");

	assert.equal(errorsOf("dhcp4", config, (tabs) => {
		tabs.find((tab) => tab.subnet === "10.10.0.0/16").enabled = true;
	})[0], "10.10.0.0/16: Interface: an interface device is required");
});

test("the same subnet twice is refused, as Kea would", () => {
	const config = load("kea-dhcp4-rich.conf");

	assert.deepEqual(errorsOf("dhcp4", config, (tabs) => {
		tabs.find((tab) => tab.subnet === "10.10.0.0/16").subnet = "192.168.1.7/24";
	}).filter((message) => /Subnet:/.test(message)),
		[ "10.10.0.0/16: Subnet: another subnet of this configuration has the same prefix: 192.168.1.7/24" ]);

	/* Also across a shared network, and for a subnet that is new. */
	assert.match(errorsOf("dhcp4", config, (tabs) => {
		const wan = tabFor(tabs, "eth1");

		wan.subnet = "10.20.0.0/24";
		wan.pools.push(Object.assign(model.newPool(), { pool: "10.20.0.60 - 10.20.0.70" }));
	}).join("\n"), /wan \(eth1\): Subnet: another subnet of this configuration has the same prefix/);

	/* Subnets that overlap without being the same are fine for Kea. */
	assert.ok(roundTrip("dhcp4", config, (tabs) => {
		tabs.find((tab) => tab.subnet === "10.10.0.0/16").subnet = "10.10.0.0/15";
	}).config);
});

/* ---- shared networks --------------------------------------------------- */

test("a subnet of a shared network has a tab and is edited in place", () => {
	const config = load("kea-dhcp4-rich.conf");
	const tabs = model.buildTabs("dhcp4", config, INTERFACES);
	const shared = tabs.find((tab) => tab.subnet === "10.20.0.0/24");

	assert.equal(shared.label, "floor2: 10.20.0.0/24");
	assert.equal(shared.container, 0);
	assert.deepEqual(shared.pools.map((row) => row.pool), [ "10.20.0.10 - 10.20.0.50" ]);

	shared.router = "10.20.0.1";

	const result = model.applyTabs("dhcp4", config, tabs);

	assert.deepEqual(diffPaths(config, result.config),
		[ "/Dhcp4/shared-networks/0/subnet4/0/option-data" ]);
	assert.deepEqual(result.config.Dhcp4["shared-networks"][0].subnet4[0]["option-data"],
		[ { name: "routers", data: "10.20.0.1" } ]);
	assert.deepEqual(result.config.Dhcp4.subnet4, config.Dhcp4.subnet4);
});

test("removing a subnet of a shared network leaves the network in place", () => {
	const config = load("kea-dhcp4-rich.conf");
	const result = roundTrip("dhcp4", config, (tabs) => {
		tabs.find((tab) => tab.subnet === "10.20.0.0/24").removed = true;
	});

	assert.deepEqual(result.config.Dhcp4["shared-networks"],
		[ { name: "floor2", relay: { "ip-addresses": [ "10.20.0.1" ] }, subnet4: [] } ]);
	assert.deepEqual(result.config.Dhcp4.subnet4, config.Dhcp4.subnet4);
});

/* ---- listening interfaces ---------------------------------------------- */

test("interface entries the editor does not manage are preserved", () => {
	const config = {
		Dhcp4: {
			"interfaces-config": { interfaces: [ "*", "br-lan/192.168.1.1", "tun0" ], "re-detect": false },
			subnet4: [ { id: 1, subnet: "192.168.1.0/24", "interface": "br-lan" } ]
		}
	};

	assert.equal(model.listensOnAll("dhcp4", config), true);
	assert.equal(tabFor(model.buildTabs("dhcp4", config, INTERFACES), "br-lan").enabled, true);
	assert.deepEqual(roundTrip("dhcp4", config).config, config);

	const result = roundTrip("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").enabled = false;
		tabFor(tabs, "br-guest").enabled = true;
		tabFor(tabs, "br-guest").subnet = "192.168.50.0/24";
	});

	/* Listening on br-guest is new, so the retries for the sockets come with it. */
	assert.deepEqual(result.config.Dhcp4["interfaces-config"], {
		interfaces: [ "*", "tun0", "br-guest/192.168.50.1" ],
		"re-detect": false,
		"service-sockets-max-retries": 60,
		"service-sockets-retry-wait-time": 2000
	});
});

/*
 * Kea opens its sockets once, when it starts. Started at boot before the
 * interface is ready, it runs without listening unless it is told to retry.
 */
function listening(extra) {
	return {
		Dhcp4: {
			"interfaces-config": Object.assign({ interfaces: [ "br-lan" ] }, extra),
			subnet4: [ { id: 1, subnet: "192.168.1.0/24", "interface": "br-lan" } ]
		}
	};
}

function enableGuest(tabs) {
	tabFor(tabs, "br-guest").enabled = true;
	tabFor(tabs, "br-guest").subnet = "192.168.50.0/24";
}

/*
 * With the device alone, Kea opens a socket for each IPv4 address of the
 * device and answers every request once per socket. A device that is newly
 * listened on therefore comes with the first address of its interface.
 */
test("a new DHCPv4 interface is listened on with its own address", () => {
	const both = roundTrip("dhcp4", { Dhcp4: {} }, (tabs) => {
		tabFor(tabs, "br-lan").enabled = true;
		tabFor(tabs, "br-lan").subnet = "192.168.1.0/24";
		enableGuest(tabs);
	});

	assert.deepEqual(both.config.Dhcp4["interfaces-config"].interfaces,
		[ "br-lan/192.168.1.1", "br-guest/192.168.50.1" ]);

	/* An entry already in the file stays as it is written. */
	assert.deepEqual(roundTrip("dhcp4", listening(), enableGuest).config.Dhcp4["interfaces-config"].interfaces,
		[ "br-lan", "br-guest/192.168.50.1" ]);

	/* Two addresses of one device, written by hand, both stay. */
	const two = roundTrip("dhcp4", {
		Dhcp4: {
			"interfaces-config": { interfaces: [ "br-lan/192.168.1.1", "br-lan/192.168.1.2" ] },
			subnet4: [ { id: 1, subnet: "192.168.1.0/24", "interface": "br-lan" } ]
		}
	}, enableGuest);

	assert.deepEqual(two.config.Dhcp4["interfaces-config"].interfaces,
		[ "br-lan/192.168.1.1", "br-lan/192.168.1.2", "br-guest/192.168.50.1" ]);

	/* No static address: the device alone. */
	const wan = roundTrip("dhcp4", { Dhcp4: {} }, (tabs) => {
		tabFor(tabs, "eth1").enabled = true;
		tabFor(tabs, "eth1").subnet = "192.0.2.0/24";
	});

	assert.deepEqual(wan.config.Dhcp4["interfaces-config"].interfaces, [ "eth1" ]);

	/* DHCPv6: an address after the device would mean unicast. */
	const six = roundTrip("dhcp6", { Dhcp6: {} }, (tabs) => {
		tabFor(tabs, "br-lan").enabled = true;
		tabFor(tabs, "br-lan").subnet = "fd00:1::/64";
	});

	assert.deepEqual(six.config.Dhcp6["interfaces-config"].interfaces, [ "br-lan" ]);
});

test("making Kea listen on an interface adds retries for the sockets", () => {
	const fresh = roundTrip("dhcp4", { Dhcp4: {} }, (tabs) => {
		tabFor(tabs, "br-lan").enabled = true;
		tabFor(tabs, "br-lan").subnet = "192.168.1.0/24";
	});

	assert.deepEqual(fresh.config.Dhcp4["interfaces-config"], {
		interfaces: [ "br-lan/192.168.1.1" ],
		"service-sockets-max-retries": 60,
		"service-sockets-retry-wait-time": 2000
	});

	const second = roundTrip("dhcp4", listening(), enableGuest);

	assert.deepEqual(second.config.Dhcp4["interfaces-config"], {
		interfaces: [ "br-lan", "br-guest/192.168.50.1" ],
		"service-sockets-max-retries": 60,
		"service-sockets-retry-wait-time": 2000
	});
});

test("the retries are added only with a new interface, and only when the file says nothing", () => {
	/* Another edit of a file that listens without retries does not touch them. */
	const edited = roundTrip("dhcp4", listening(), (tabs) => {
		tabFor(tabs, "br-lan").router = "192.168.1.254";
	});

	assert.deepEqual(edited.config.Dhcp4["interfaces-config"], { interfaces: [ "br-lan" ] });

	/* Nor does switching an interface off. */
	const off = roundTrip("dhcp4", listening(), (tabs) => {
		tabFor(tabs, "br-lan").enabled = false;
	});

	assert.deepEqual(off.config.Dhcp4["interfaces-config"], { interfaces: [] });

	/* What the file says stays, also when it is one of the two only. */
	for (const extra of [ { "service-sockets-max-retries": 5 }, { "service-sockets-retry-wait-time": 500 },
	                      { "service-sockets-max-retries": 0 } ]) {
		const result = roundTrip("dhcp4", listening(extra), enableGuest);

		assert.deepEqual(result.config.Dhcp4["interfaces-config"],
			Object.assign({ interfaces: [ "br-lan", "br-guest/192.168.50.1" ] }, extra));
	}
});

test("the retries for the sockets are fields of the global settings", () => {
	const config = listening({ "service-sockets-max-retries": 5 });
	const global = model.buildGlobal("dhcp4", config);

	assert.equal(global.socketRetries, "5");
	assert.equal(global.socketRetryWait, "");
	assert.equal(model.buildGlobal("dhcp4", { Dhcp4: {} }).socketRetries, "");

	const set = roundTrip("dhcp4", listening(), (tabs, settings) => {
		settings.socketRetries = "60";
		settings.socketRetryWait = "2000";
	});

	assert.deepEqual(diffPaths(listening(), set.config).sort(), [
		"/Dhcp4/interfaces-config/service-sockets-max-retries",
		"/Dhcp4/interfaces-config/service-sockets-retry-wait-time"
	]);
	assert.equal(set.config.Dhcp4["interfaces-config"]["service-sockets-max-retries"], 60);

	const cleared = roundTrip("dhcp4", config, (tabs, settings) => {
		settings.socketRetries = "";
	});

	assert.deepEqual(cleared.config.Dhcp4["interfaces-config"], { interfaces: [ "br-lan" ] });

	const fresh = roundTrip("dhcp4", { Dhcp4: {} }, (tabs, settings) => {
		settings.socketRetries = "10";
	});

	assert.deepEqual(fresh.config.Dhcp4["interfaces-config"], { "service-sockets-max-retries": 10 });

	assert.match(errorsOf("dhcp4", listening(), (tabs, settings) => {
		settings.socketRetries = "often";
	})[0], /Global settings: Socket Retries: not a whole number/);
	assert.equal(model.fieldError("dhcp4", { socketRetryWait: "2s" }, "socketRetryWait") !== null, true);
	assert.equal(model.fieldError("dhcp4", { socketRetryWait: "2000" }, "socketRetryWait"), null);
});

test("what the user sets for the retries is not overruled by the form", () => {
	/* Cleared on purpose in the same save that adds an interface. */
	const cleared = roundTrip("dhcp4", listening({ "service-sockets-max-retries": 5 }), (tabs, settings) => {
		settings.socketRetries = "";
		enableGuest(tabs);
	});

	assert.deepEqual(cleared.config.Dhcp4["interfaces-config"], { interfaces: [ "br-lan", "br-guest/192.168.50.1" ] });

	/* One of the two set by hand: the other is not filled in behind the user's back. */
	const one = roundTrip("dhcp4", listening(), (tabs, settings) => {
		settings.socketRetries = "3";
		enableGuest(tabs);
	});

	assert.deepEqual(one.config.Dhcp4["interfaces-config"],
		{ interfaces: [ "br-lan", "br-guest/192.168.50.1" ], "service-sockets-max-retries": 3 });
});

test("a tab knows whether OpenWrt serves DHCP on its interface", () => {
	const tabs = model.buildTabs("dhcp4", { Dhcp4: {} }, INTERFACES);

	assert.equal(tabFor(tabs, "br-lan").served, true);
	assert.equal(tabFor(tabs, "br-guest").served, false);
	assert.equal(tabFor(model.buildTabs("dhcp6", { Dhcp6: {} }, INTERFACES), "br-lan").served, false);
});

/* ---- stock sample entries ---------------------------------------------- */

const SAMPLE4 = {
	Dhcp4: {
		"interfaces-config": { interfaces: [] },
		"option-data": [
			{ name: "domain-name-servers", data: "192.0.2.1, 192.0.2.2" },
			{ code: 15, data: "example.org" },
			{ name: "ntp-servers", data: "192.168.1.1" }
		],
		"client-classes": [
			{ name: "voip", test: "substring(option[60].hex,0,6) == 'Aastra'", "next-server": "192.0.2.254" },
			{ name: "voip-phones", test: "member('voip')" }
		],
		subnet4: [
			{
				id: 1,
				subnet: "192.0.2.0/24",
				pools: [ { pool: "192.0.2.1 - 192.0.2.200" } ],
				reservations: [ { duid: "01:02:03:04:05", "ip-address": "192.0.2.203" } ]
			}
		]
	}
};

test("stock sample entries get no tab, survive a save and are removed only on request", () => {
	const tabs = model.buildTabs("dhcp4", SAMPLE4, INTERFACES);

	assert.equal(tabs.some((tab) => tab.subnet === "192.0.2.0/24"), false);
	assert.deepEqual(model.countSamples("dhcp4", SAMPLE4), { subnets: 1, options: 2, classes: 1 });

	const saved = roundTrip("dhcp4", SAMPLE4, (edited) => {
		tabFor(edited, "br-lan").subnet = "192.168.1.0/24";
	}).config;

	assert.deepEqual(saved.Dhcp4.subnet4[0], SAMPLE4.Dhcp4.subnet4[0]);
	assert.equal(saved.Dhcp4.subnet4[1].id, 2);
	assert.deepEqual(saved.Dhcp4["option-data"], SAMPLE4.Dhcp4["option-data"]);

	const cleaned = model.removeSamples("dhcp4", saved);

	assert.deepEqual(cleaned.Dhcp4.subnet4.map((subnet) => subnet.subnet), [ "192.168.1.0/24" ]);
	assert.deepEqual(cleaned.Dhcp4["option-data"], [ { name: "ntp-servers", data: "192.168.1.1" } ]);
	assert.deepEqual(cleaned.Dhcp4["client-classes"], [ { name: "voip-phones", test: "member('voip')" } ]);
	assert.deepEqual(model.countSamples("dhcp4", cleaned), { subnets: 0, options: 0, classes: 0 });
});

test("a documentation-range subnet bound to an interface is not a sample", () => {
	const config = { Dhcp4: { subnet4: [ { id: 1, subnet: "192.0.2.0/24", "interface": "br-lan" } ] } };

	assert.equal(model.countSamples("dhcp4", config).subnets, 0);
	assert.equal(tabFor(model.buildTabs("dhcp4", config, INTERFACES), "br-lan").subnet, "192.0.2.0/24");
});

/* ---- text comparison --------------------------------------------------- */

test("lineDiff shows changed lines with context and marks gaps", () => {
	const before = [ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j" ].join("\n");
	const after = [ "a", "b", "C", "d", "e", "f", "g", "h", "i", "j", "k" ].join("\n");

	assert.deepEqual(model.lineDiff(before, after, 1), [
		{ op: " ", text: "b" },
		{ op: "-", text: "c" },
		{ op: "+", text: "C" },
		{ op: " ", text: "d" },
		{ op: "@", text: "" },
		{ op: " ", text: "j" },
		{ op: "+", text: "k" }
	]);
	assert.deepEqual(model.lineDiff("same\ntext", "same\ntext"), []);
	assert.deepEqual(model.lineDiff("", "x"), [ { op: "-", text: "" }, { op: "+", text: "x" } ]);
});

test("lineDiff of an editor save lists exactly the edited line", () => {
	const config = load("kea-dhcp4-rich.conf");
	const result = roundTrip("dhcp4", config, (tabs) => {
		tabFor(tabs, "br-lan").router = "192.168.1.254";
	});
	const changed = model.lineDiff(model.serialize(config), model.serialize(result.config))
		.filter((line) => line.op === "-" || line.op === "+");

	assert.deepEqual(changed.map((line) => line.op + line.text.trim()), [
		"-\"data\": \"192.168.1.1\"",
		"+\"data\": \"192.168.1.254\""
	]);
});

/* ---- stock configs of an installed Kea package (optional) -------------- */

const stockDir = process.env.KEA_STOCK_DIR;

for (const [ family, file ] of [ [ "dhcp4", "kea-dhcp4.conf" ], [ "dhcp6", "kea-dhcp6.conf" ] ]) {
	test(family + ": stock " + file + " survives a save without edits",
		{ skip: !stockDir && "KEA_STOCK_DIR is not set" }, () => {
			const parsed = model.parseConfig(fs.readFileSync(path.join(stockDir, file), "utf8"));

			assert.equal(parsed.error, null);
			assert.equal(parsed.hasComments, true);
			assert.deepEqual(roundTrip(family, parsed.config).config, parsed.config);
		});
}
