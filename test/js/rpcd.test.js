// SPDX-License-Identifier: Apache-2.0

"use strict";

/*
 * The backend runs inside rpcd. A ubus call made from there to an object
 * that rpcd serves itself is not answered before it times out, 30 seconds
 * later, and rpcd answers nobody else meanwhile: all of LuCI waits.
 *
 * It happened with "ha-cluster nodes", an object of the rpcd plugin of
 * luci-app-ha-cluster, and did not show in any test, because no test target
 * had that plugin. So the objects the backend calls are listed here. One
 * that is served by rpcd, by any package, must not be added: let the pages
 * call it instead, as backend.js does for the nodes of a cluster.
 */

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

/* procd serves "service", netifd "network.interface". Both are processes of their own. */
const SERVED_ELSEWHERE = [ "service", "network.interface" ];

const ROOT = path.join(__dirname, "..", "..", "luci-app-kea");
const SOURCES = [
	...fs.readdirSync(path.join(ROOT, "ucode", "kea")).map((name) => path.join(ROOT, "ucode", "kea", name)),
	path.join(ROOT, "root", "usr", "share", "rpcd", "ucode", "luci.kea")
];

test("the backend calls no ubus object that rpcd serves", () => {
	const called = [];

	for (const file of SOURCES) {
		const text = fs.readFileSync(file, "utf8");

		for (const match of text.matchAll(/\.call\(\s*(['"])([^'"]+)\1/g))
			called.push([ path.basename(file), match[2] ]);

		/* A call with a computed object name could not be checked here. */
		assert.doesNotMatch(text, /\.call\(\s*[^'"\s)]/, path.basename(file) + ": a ubus object that is not a literal");
	}

	assert.ok(called.length > 0, "the check found the calls it is meant to look at");

	for (const [ file, object ] of called)
		assert.ok(SERVED_ELSEWHERE.includes(object), file + " calls the ubus object " + object);
});

test("a backup is put back with the checks that keep foreign files out", () => {
	const text = fs.readFileSync(path.join(ROOT, "root", "usr", "share", "rpcd", "ucode", "luci.kea"), "utf8");

	assert.match(text, /config\.restore\(ctx, request\.args\.name, request\.args\.id, null, null, config\.SHARED\)/);
});

test("whatever starts Kea with its files is asked about on a pair", () => {
	const text = fs.readFileSync(path.join(ROOT, "root", "usr", "share", "rpcd", "ucode", "luci.kea"), "utf8");

	assert.match(text, /request\.args\.action in \[ 'start', 'reload', 'restart' \] && !request\.args\.anyway/);
});

test("historical diagnostic text needs raw configuration privileges", () => {
	const file = path.join(ROOT, "root", "usr", "share", "rpcd", "acl.d", "luci-app-kea.json");
	const acl = JSON.parse(fs.readFileSync(file, "utf8"))["luci-app-kea"];

	assert.ok(acl.read.ubus["luci.kea"].includes("getPair"));

	for (const method of [ "getLog", "getPairDetails", "getConfigRaw" ]) {
		assert.ok(!acl.read.ubus["luci.kea"].includes(method));
		assert.ok(acl.write.ubus["luci.kea"].includes(method));
	}
});
