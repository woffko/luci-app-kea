'use strict';

// What a user gets who may only read. The plugin of rpcd runs here as it is, with a
// router of files, and every method such a user may call is asked. A password in a URL and
// the value of a secret must not be in any answer, whatever they stand for: a name, a
// subnet, a path or an identifier.

import * as fs from 'fs';
import * as config from 'luci.kea.config';
import { test, equal, ok, tmpdir, rm_rf, done } from './lib.uc';

const PLUGIN = getenv('KEA_PLUGIN'), ACL = getenv('KEA_ACL');
const root = tmpdir();
const NOW = 1798609472;

function make(path) {
	let at = '';

	for (let part in split(path, '/'))
		if (part != '')
			fs.mkdir(at += '/' + part);
}

let routers = 0;

// The methods of the plugin on a router with these files. "options" are those of
// config.context().
function router(files, options) {
	let dir = `${root}/${routers++}`;

	for (let part in [ '/etc/kea/backups', '/etc/config', '/run', '/var/lib/kea', '/var/run/luci-app-kea', '/etc/init.d', '/usr/sbin' ])
		make(dir + part);

	fs.chmod(dir + '/var/run/luci-app-kea', 0o700);

	for (let path, text in files)
		fs.writefile(dir + path, text);

	for (let name in [ 'kea-dhcp4', 'kea-dhcp6' ]) {
		fs.writefile(`${dir}/usr/sbin/${name}`, '#!/bin/sh\n');
		fs.chmod(`${dir}/usr/sbin/${name}`, 0o755);
	}

	global.UCI = options?.uci ?? {};
	global.KEA_OPTIONS = {
		root: dir, uci_dir: dir + '/etc/config', uci_savedir: dir + '/delta', run_dir: dir + '/run', sbin_dir: dir + '/usr/sbin',
		clock: () => NOW, service_list: () => ({}), network_dump: () => ({}), control: () => ({ error: 'no-control-socket' }),
		...(options ?? {})
	};

	let source = fs.readfile(PLUGIN);
	let own = 'const ctx = config.context();';

	ok(index(source, own) > 0, 'the plugin makes its context itself');
	fs.writefile(dir + '/plugin.uc', replace(source, own, 'const ctx = config.context(global.KEA_OPTIONS);'));

	return loadfile(dir + '/plugin.uc', { raw_mode: true })()['luci.kea'];
}

// The strings and names in a value that have this in them, by their places
function found(value, mark, place) {
	let places = [];

	if (type(value) in [ 'object', 'array' ])
		for (let name, member in value)
			push(places, ...(index(`${name}`, mark) >= 0 ? [ `${place} has the name ${name}` ] : []),
				...found(member, mark, `${place}.${name}`));
	else if (type(value) == 'string' && index(value, mark) >= 0)
		push(places, `${place} is ${value}`);

	return places;
}

const READS = json(fs.readfile(ACL))['luci-app-kea'].read.ubus['luci.kea'];

// Where the mark is in what a reader gets
function leaks(methods, mark) {
	let places = [];

	for (let method in READS)
		for (let name in (method in [ 'getConfig', 'listBackups' ] ? [ 'dhcp4', 'dhcp6' ] : [ null ]))
			push(places, ...found(methods[method].call({ args: { name } }), mark, method));

	return places;
}

const LEASES4 = 'address,hwaddr,client_id,valid_lifetime,expire,subnet_id,fqdn_fwd,fqdn_rev,hostname,state,user_context,pool_id\n' +
	`192.0.2.60,aa:bb:cc:dd:ee:09,,7200,${NOW + 5000},1,0,0,HOSTNAME,0,,0\n`;

const HOSTS = [
	{ '.name': 'known', '.type': 'host', name: 'known', mac: 'aa:bb:cc:dd:ee:01', ip: '192.0.2.50' },
	{ '.name': 'taken', '.type': 'host', name: 'taken', mac: 'aa:bb:cc:dd:ee:02', ip: '192.0.2.51' },
	{ '.name': 'nowhere', '.type': 'host', name: 'nowhere', mac: 'aa:bb:cc:dd:ee:03', ip: '203.0.113.5' }
];

// A file of kea-dhcp4 with this in every place that an answer may name
function everywhere(value) {
	return sprintf('%J', { Dhcp4: {
		'lease-database': { type: 'memfile', name: type(value) == 'string' ? '/tmp/' + value : value },
		'hooks-libraries': [ { library: 'libdhcp_ha.so', parameters: { 'high-availability': [ {
			'this-server-name': value, mode: 'hot-standby',
			peers: [ { name: value, url: 'http://192.0.2.1:8001/', role: 'primary' }, { name: 'other', url: 'http://192.0.2.2:8001/', role: 'standby' } ]
		} ] } } ],
		loggers: [ { name: value, 'output-options': [ { output: value } ] } ],
		subnet4: [
			{ id: 1, subnet: '192.0.2.0/24', interface: value, reservations: [
				{ 'hw-address': 'aa:bb:cc:dd:ee:01', 'ip-address': value }, { 'client-id': value, 'ip-address': '192.0.2.51' } ] },
			{ id: 2, subnet: value, pools: [ { pool: value } ] }
		],
		'shared-networks': [ { name: value, interface: value, subnet4: [ { id: 3, subnet: '198.51.100.0/24' } ] } ]
	} });
}

test('every method for readers has its answers looked at', () => {
	let source = fs.readfile(PLUGIN);
	let listed = split(split(source, 'const FOR_READERS = [')[1], ']')[0];

	equal(sort(map(match(listed, /'[A-Za-z]+'/g), name => substr(name[0], 1, length(name[0]) - 2))),
		sort(filter(READS, name => !(name in [ 'getConfig', 'validate' ]))));
});

test('no answer to a reader has the password of a URL, whatever the URL stands for', () => {
	let methods = router({
		'/etc/kea/kea-dhcp4.conf': everywhere('http://name:MARK@192.0.2.9/'),
		'/var/lib/kea/kea-leases4.csv': LEASES4
	}, { uci: { dhcp: HOSTS } });

	equal(leaks(methods, 'MARK'), []);

	let notes = join(' ', map(methods.importDnsmasqDryRun.call({ args: {} }).import.entries, entry => join(' ', entry.notes)));

	ok(index(notes, 'reserved in Kea for http://name:********@192.0.2.9/') >= 0, notes);
	ok(index(notes, 'Kea reserves http://name:********@192.0.2.9/ for') >= 0, notes);
	equal(methods.getPair.call({ args: {} }).pair.me, 'http://name:********@192.0.2.9/');
	ok(match(methods.getLeases.call({ args: {} }).leases.dhcp4.file, /tmp\/http:\/\/name:\*{8}@192\.0\.2\.9\/$/));
});

test('nor the name of a client that Kea wrote to its leases', () => {
	let methods = router({
		'/etc/kea/kea-dhcp4.conf': '{ "Dhcp4": { "subnet4": [ { "id": 1, "subnet": "192.0.2.0/24", "interface": "http://name:MARK@h/" } ] } }',
		'/var/lib/kea/kea-leases4.csv': replace(LEASES4, 'HOSTNAME', 'http://name:MARK@h/')
	});
	let leases = methods.getLeases.call({ args: {} }).leases.dhcp4;

	equal(leaks(methods, 'MARK'), []);
	equal([ leases.items[0].hostname, leases.subnets ],
		[ 'http://name:********@h/', { '1': { subnet: '192.0.2.0/24', interface: 'http://name:********@h/' } } ]);
});

test('nor an object with a secret where Kea wants a string, or a piece of the file', () => {
	for (let value in [ { password: 'MARK' }, [ { secret: 'MARK' } ], 'eth0", "password": "MARK' ]) {
		let methods = router({
			'/etc/kea/kea-dhcp4.conf': everywhere(value),
			'/var/lib/kea/kea-leases4.csv': LEASES4
		}, { uci: { dhcp: HOSTS } });

		// The string is one to JSON, and nothing in the file calls it a secret.
		equal(filter(leaks(methods, 'MARK'), place => index(place, 'getConfig.content') != 0), []);
	}
});

test('nor what a daemon says of its servers, and what the partner wrote', () => {
	let mark = 'http://name:MARK@h/';
	let shared = sprintf('%J', { Dhcp4: { 'hooks-libraries': [ { library: 'libdhcp_ha.so', parameters: { 'high-availability': [ {
		'this-server-name': '@this-node', peers: [ { name: mark, url: 'http://192.0.2.1:8001/' }, { name: 'other', url: 'http://192.0.2.2:8001/' } ]
	} ] } } ] } });
	let methods = router({ '/etc/kea/kea-dhcp4.conf': '{ "Dhcp4": {} }', '/etc/config/kea-pair': 'x' }, {
		service_list: name => name == 'kea' ? { kea: { instances: { dhcp4: { running: true } } } } : {},
		control: () => ({ result: 0, arguments: { uptime: 5, sockets: { status: 'ready', errors: [ mark ] }, 'high-availability': [ {
			'ha-mode': 'hot-standby', 'ha-servers': { local: { 'server-name': mark, role: 'primary', state: 'hot-standby' },
				remote: { 'server-name': mark, role: 'standby', 'last-state': 'hot-standby' } } } ] } }),
		uci: { 'kea-pair': [
			{ '.name': 'pair', '.type': 'pair', format: '1', enabled: '1', changed: '900', seen: '0', ack: '{}', retry: '0' },
			{ '.name': 'dhcp4', '.type': 'item', version: '1000-ab', time: '1000', author: mark, content: shared },
			{ '.name': 'n1', '.type': 'node', name: mark, label: mark, seq: '2', state: sprintf('%J', {
				items: { dhcp4: { version: '1000-ab', state: 'refused', code: mark, detail: mark } },
				lost: [ { item: 'dhcp4', time: 1000, by: mark, at: 1001 } ], since: 900, left: false }) },
			{ '.name': 'n2', '.type': 'node', name: 'other', label: 'other', seq: '2', state: '{}' } ] }
	});

	equal(leaks(methods, 'MARK'), []);
	equal(methods.getDaemonState.call({ args: {} }).daemons.dhcp4.ha[0].remote.name, 'http://name:********@h/');
	equal(methods.getPair.call({ args: {} }).pair.nodes[0].name, 'http://name:********@h/');
	// Who may change the pair gets the names as they are: a button sends them back.
	equal(methods.getPairDetails.call({ args: {} }).pair.nodes[0].name, mark);
});

test('nor the name of a file that is to be included', () => {
	let text = '{ "Dhcp4": { <?include "http://name:MARK@h/a.json"?> } }\n';
	let checked = file => ({ valid: false, output: `Syntax check failed with: Can't open include file http://name:MARK@h/a.json` });

	for (let files in [
		{ '/etc/kea/kea-dhcp4.conf': text },
		{ '/etc/kea/kea-dhcp4.conf': replace(text, '}', ', "password": "MARK" }') },
		// A comment in front, on lines of its own, and the name in a comment
		{ '/etc/kea/kea-dhcp4.conf': '# <?include "http://name:MARK@h/a.json"?>\n// MARK\n' + text },
		{ '/etc/kea/kea-dhcp4.conf': replace(text, 'include ', 'include\n\t') }
	]) {
		let methods = router(files, { validator: checked });
		let shown = methods.getConfig.call({ args: { name: 'dhcp4' } });

		equal(leaks(methods, 'MARK'), []);
		ok(index(shown.content, '<?include "http://name:********@h/a.json"?>') > 0, shown.content);
		equal(length(split(shown.content, '\n')), length(split(files['/etc/kea/kea-dhcp4.conf'], '\n')));
		ok(index(methods.getConfigRaw.call({ args: { name: 'dhcp4' } }).content, 'name:MARK@') > 0);
	}
});

test('nor when that name is written as JSON would have it', () => {
	for (let name in [ 'http:\\/\\/name:MARK@h/a.json', 'http\\u003a//name:MARK@h/a.json', 'http://name\\u003aMARK@h/a.json', 'http://name:MARK\\u0040h/a.json' ])
		for (let inside in [ false, true ]) {
			let methods = router({}, { validator: () => ({ valid: false, output: `Syntax check failed with: Can't open include file ${name}` }) });
			let dir = global.KEA_OPTIONS.root, directive = `<?include "${name}"?>`;

			fs.writefile(dir + '/etc/kea/b.json', directive);
			fs.writefile(dir + '/etc/kea/kea-dhcp4.conf', `{ "Dhcp4": {\n${inside ? `<?include "${dir}/etc/kea/b.json"?>` : directive}\n} }\n`);
			equal(leaks(methods, 'MARK'), [], name);
			equal(length(split(methods.getConfig.call({ args: { name: 'dhcp4' } }).content, '\n')), 4);
		}

	// So may Kea quote it in what another answer tells.
	equal(config.for_reader('no file http:\\/\\/name:MARK@h/a.json'), 'no file http://name:********@h/a.json');
	equal(config.for_reader('C:\\kea a@b http:\\/\\/h/'), 'C:\\kea a@b http:\\/\\/h/', 'and what has no password stays as it is');
});

test('a list of what was not taken over is cut for a page, and by the plugin', () => {
	let methods = router({ '/etc/kea/kea-dhcp4.conf': '{ "Dhcp4": { "subnet4": [ { "id": 1, "subnet": "192.0.2.0/24" } ] } }' },
		{ validator: () => ({ valid: true, output: '' }), control: () => ({ result: 0, arguments: {} }) });

	let file = global.KEA_OPTIONS.root + '/dhcp.leases';

	fs.writefile(file, join('\n', map(split(sprintf('%300s', ''), ''), () => `${NOW - 5} 02:00:00:00:00:cc 192.0.2.7 gone *`)));
	global.UCI = { dhcp: [ { '.name': 'd', '.type': 'dnsmasq', leasefile: file } ] };

	let moved = methods.moveDnsmasqLeases.call({ args: {} });

	equal([ moved.result, length(moved.skipped), moved.more ], [ true, 200, 100 ]);

	let imported = methods.importDnsmasqCommit.call({ args: { entries: map(split(sprintf('%300s', ''), ''), (all, i) => `gone${i}:dhcp4`) } });

	equal([ imported.result, length(imported.skipped_entries), imported.more ], [ true, 200, 100 ]);
});

test('nor when only a file that is included names it', () => {
	let methods = router({ '/etc/kea/b.json': '<?include "http://name:MARK@h/a.json"?>' }, {
		validator: () => ({ valid: false, output: `Syntax check failed with: Can't open include file http://name:MARK@h/a.json` })
	});
	let dir = global.KEA_OPTIONS.root;

	fs.writefile(dir + '/etc/kea/kea-dhcp4.conf', `{ "Dhcp4": { <?include "${dir}/etc/kea/b.json"?> } }\n`);
	equal(leaks(methods, 'MARK'), []);
	equal(methods.validate.call({ args: {} }).validation.dhcp4.output, 'the file has an error [hidden]');

	// There may be a file of that name: two slashes are one to the system, and a backslash
	// is a sign like others.
	for (let name in [ 'http://name:MARK@h/a.json', 'http:\\/\\/name:MARK@h/a.json' ]) {
		let odd = dir + '/etc/kea/' + name;

		make(replace(odd, '/a.json', ''));
		fs.writefile(odd, '"valid-lifetime": "x"');
		fs.writefile(dir + '/etc/kea/b.json', `<?include "${odd}"?>`);
		global.KEA_OPTIONS.validator = () => ({ valid: false, output: `Syntax check failed with: ${odd}:1.19: got unexpected constant string` });
		methods = loadfile(dir + '/plugin.uc', { raw_mode: true })()['luci.kea'];
		equal(leaks(methods, 'MARK'), []);
		equal(methods.validate.call({ args: {} }).validation.dhcp4.output, 'error in an included file at 1.19 [hidden]');
	}
});

rm_rf(root);
done();
