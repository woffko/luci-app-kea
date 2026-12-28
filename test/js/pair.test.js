"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const { loadModule } = require("./luci-loader.js");

const pair = loadModule("kea.pair");
const UCODE = path.join(__dirname, "..", "..", "luci-app-kea", "ucode", "kea");

function state(fields) {
	return {
		pair: true, enabled: true, me: "one", service: true, transport: "ok", file: "ok", level: "ok",
		nodes: [ { name: "one", label: "node1", me: true }, { name: "two", label: "node2", me: false } ],
		items: { dhcp4: { version: "2-b", time: 2000, author: "two" }, dhcp6: { version: "1-a", time: 1000, author: "one" } },
		problems: [], lost: [], ...fields
	};
}

const problem = (code, fields) => ({ node: "two", item: "dhcp4", code, detail: "", level: "bad", ...fields });

test("every reason the backend can give has words", () => {
	const source = [ "pair.uc", "pairing.uc" ].map((name) => fs.readFileSync(path.join(UCODE, name), "utf8")).join("\n");
	const codes = new Set();

	/* "code: 'x'", "code = 'x'", also as a fallback, and the functions that make a word */
	for (const pattern of [ /code: '([a-z-]+)'/g, /code = (?:text\(said\.code\) \|\| )?'([a-z-]+)'/g,
		/code \?\? '([a-z-]+)'/g, /refuse\(memory, name, item, '([a-z-]+)'/g, /(?:waits|refused)\('([a-z-]+)'/g ])
		for (const match of source.matchAll(pattern))
			codes.add(match[1]);

	/* One of two, and what hindrance() has against a reload */
	for (const match of source.matchAll(/code: \S+ \? '([a-z-]+)' : '([a-z-]+)'/g))
		codes.add(match[1]).add(match[2]);

	const hindrance = /function hindrance\([^]*?\n}/.exec(source)[0];

	for (const match of hindrance.matchAll(/return (?:[^;]+ : )?'([a-z-]+)';/g))
		codes.add(match[1]);

	/* These are about the shared file. describe() has them, see below. */
	for (const code of [ "newer", "damaged", "ok" ])
		codes.delete(code);

	assert.ok(codes.size > 15, "found: " + [ ...codes ].join(" "));
	assert.deepEqual([ ...codes ].filter((code) => !pair.reasons.includes(code)), []);
	assert.deepEqual(pair.reasons.filter((code) => !codes.has(code)), []);
});

test("a router without a partner has nothing to show", () => {
	assert.equal(pair.describe({ pair: false }).kind, "none");
	assert.equal(pair.describe({}).kind, "none");
	assert.equal(pair.describe(null).kind, "none");
});

test("nodes that keep separate configurations are told so, and can be joined", () => {
	const said = pair.describe(state({ enabled: false }));

	assert.equal(said.kind, "apart");
	assert.equal(said.canStart, true);
	assert.match(said.lines[0], /^This server and node2 stand in/);

	const alone = pair.describe(state({ enabled: false, transport: "no-cluster" }));

	assert.equal(alone.canStart, false);
	assert.match(alone.lines[0], /ha-cluster/);

	const joining = pair.describe(state({ enabled: false, transport: "joining" }));

	assert.equal(joining.canStart, false);
	assert.match(joining.lines[0], /joining the cluster/);
	assert.equal(pair.describe(state({ transport: "joining" })).kind, "wait");
});

test("an identical pair names the last change", () => {
	const said = pair.describe(state());

	assert.deepEqual([ said.kind, said.title ], [ "ok", "The last reported configurations match" ]);
	assert.match(said.lines[1], /made on node2\.$/);
	assert.equal(said.canRetry, false);
});

test("a refusal names the node, the daemon and what Kea said", () => {
	const said = pair.describe(state({ level: "bad", problems: [ problem("invalid", { detail: "no such hook" }) ] }));

	assert.equal(said.title, "The pair is not identical");
	assert.deepEqual(said.lines, [ "node2 refused the configuration of kea-dhcp4: Kea on that node does not accept it. no such hook" ]);
	assert.equal(said.canRetry, true);
});

test("one reason for several files is told once", () => {
	const said = pair.describe(state({ level: "wait", problems: [
		problem("behind"), problem("behind", { item: "dhcp6" }), problem("behind", { item: "services" })
	] }));

	assert.deepEqual(said.lines, [ "node2 has not taken over the latest change of kea-dhcp4, kea-dhcp6, the list of enabled daemons yet." ]);
	assert.equal(said.canRetry, false);
});

test("text of the backend is put in as it is", () => {
	const said = pair.describe(state({ level: "bad", problems: [ problem("invalid", { detail: "%1$s $& %d" }) ] }));

	assert.match(said.lines[0], /%1\$s \$& %d$/);
});

test("a pair that cannot exchange anything is never called identical", () => {
	for (const fields of [ { service: false }, { transport: "not-listed" }, { transport: "no-cluster" }, { file: "newer" }, { file: "damaged" } ]) {
		const said = pair.describe(state(fields));

		assert.equal(said.kind, "bad", JSON.stringify(fields));
		assert.equal(said.lines.length, 1);
	}
});

test("a file of a later version is told before anything else, and nothing can be asked for", () => {
	const said = pair.describe(state({ enabled: false, file: "newer" }));

	assert.deepEqual([ said.kind, said.canStart, said.canStop ], [ "bad", false, false ]);
	assert.match(said.lines[0], /later version/);
});

test("a node that does not know its name says what to check", () => {
	const problems = [ { node: "", item: "dhcp4", code: "unknown-name", detail: "one", level: "wait" } ];
	const said = pair.describe(state({ me: "", level: "wait", problems }));

	assert.match(said.lines[0], /does not know which server of the pair it is.*\(one\).*in the peer URL of this server/);
	problems[0].detail = "";
	assert.doesNotMatch(pair.describe(state({ me: "", level: "wait", problems })).lines[0], /\(\)|%/);
});

test("a pair can be ended, nodes that are apart cannot", () => {
	assert.equal(pair.describe(state()).canStop, true);
	assert.equal(pair.describe(state({ enabled: false })).canStop, false);
});

test("a read-only report is understandable without diagnostic text", () => {
	const said = pair.describe(state({ level: "bad", problems: [ problem("not-installed"), problem("unapplied") ] }));

	assert.deepEqual(said.lines, [
		"node2 lacks a package needed by kea-dhcp4.",
		"node2 has a saved change to another daemon. Applying kea-dhcp4 would also apply that change."
	]);
});

test("a request that was not taken says why", () => {
	assert.match(pair.refusal(state(), { result: false, code: "no-cluster", error: "x" }), /^ha-cluster is not set up/);
	assert.equal(pair.refusal(state(), { result: false, code: "wrong-name", item: "dhcp4", node: "one", detail: "one" }),
		"The file of kea-dhcp4 on node1 has the name of another server of the pair. By its address this one is one: correct the name of this server under High availability.");
	assert.equal(pair.refusal(state(), { error: "no lock" }), "The request was not taken: no lock");
	assert.equal(pair.refusal(state(), {}), "The request was not taken: no answer");
});

test("a replaced change names both nodes and its backup", () => {
	const lost = { node: "one", item: "dhcp4", time: 1500, by: "two", backup: "20260101T000000Z", at: 1600 };
	const said = pair.describe(state({ lost: [ lost, { ...lost, backup: "" } ] }));

	assert.equal(said.kind, "ok");
	assert.match(said.replaced[0], /^The change of kea-dhcp4 made on node1 .* made on node2, where it was not known .* backup 20260101T000000Z on node1,/);
	assert.doesNotMatch(said.replaced[1], /backup/);
});

test("a service conflict shows the three previous switch positions", () => {
	const lost = { node: "one", item: "services", time: 1500, by: "two", backup: "", at: 1600,
		services: { dhcp6: true, dhcp_ddns: false, ctrl_agent: true } };
	const said = pair.describe(state({ lost: [ lost ] }));

	assert.match(said.replaced[0], /kea-dhcp6 on, kea-dhcp-ddns off, kea-ctrl-agent on/);
});
