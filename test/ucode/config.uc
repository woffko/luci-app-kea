'use strict';

import * as fs from 'fs';
import { test, equal, ok, tmpdir, rm_rf, mode, done } from './lib.uc';
import * as config from 'luci.kea.config';
import * as jsonc from 'luci.kea.jsonc';

// These tests replace the Kea binary with a validator that accepts any JSON
// object, so they run on any machine. test/ucode/target/config.uc repeats
// the important cases with the real binary.

const root = tmpdir();
let now = 1794415113;        // 2026-11-11 16:38:33 UTC

const ctx = config.context({
	root,
	run_dir: root + '/run',
	sbin_dir: root + '/sbin',
	clock: () => now,
	validator: (name, file) => {
		try {
			return type(json(fs.readfile(file))) == 'object' ?
				{ valid: true, output: 'accepted ' + name } :
				{ valid: false, output: 'not an object' };
		}
		catch (e) {
			return { valid: false, output: e.message };
		}
	}
});

const file = config.path(ctx, 'dhcp4');
const body = n => sprintf('{\n\t"Dhcp4": {\n\t\t"valid-lifetime": %d\n\t}\n}\n', n);

function backups() {
	return map(config.list_backups(ctx, 'dhcp4').items, item => item.id);
}

test('paths and names', () => {
	equal(file, root + '/etc/kea/kea-dhcp4.conf');
	equal(config.path(ctx, 'dhcp_ddns'), root + '/etc/kea/kea-dhcp-ddns.conf');
	equal(config.path(ctx, 'nope'), null);
	equal(config.binary(ctx, 'ctrl_agent'), root + '/sbin/kea-ctrl-agent');
});

test('read reports a missing file and an unknown name', () => {
	equal(config.read(ctx, 'nope'), { result: false, error: 'invalid config name' });
	equal(config.read(ctx, 'dhcp4'),
		{ result: false, error: 'config file does not exist', missing: true, path: file });
});

test('the first save creates the file without a backup', () => {
	let saved = config.save(ctx, 'dhcp4', body(1));

	equal(saved, { result: true, path: file, backup: '', validation: 'accepted dhcp4', warnings: [],
		revision: config.revision(file) });
	equal(fs.readfile(file), body(1));
	equal(mode(file), '600');
	equal(backups(), []);
});

test('read returns the content byte for byte', () => {
	let read = config.read(ctx, 'dhcp4');

	equal(read.result, true);
	equal(read.content, body(1));
	equal(read.valid, true);
	equal(read.path, file);
});

test('a save backs up the previous file', () => {
	let saved = config.save(ctx, 'dhcp4', body(2));

	equal(saved.backup, '20261111T163833Z');
	equal(fs.readfile(file), body(2));
	equal(fs.readfile(ctx.backup_dir + '/kea-dhcp4.20261111T163833Z.conf'), body(1));
	equal(mode(ctx.backup_dir), '700');
	equal(mode(ctx.backup_dir + '/kea-dhcp4.20261111T163833Z.conf'), '600');
});

test('content the validator rejects changes nothing', () => {
	let saved = config.save(ctx, 'dhcp4', '{ broken');

	equal(saved.result, false);
	equal(saved.error, 'validation failed');
	ok(saved.validation, 'the validator output is returned');
	equal(fs.readfile(file), body(2));
	equal(backups(), [ '20261111T163833Z' ]);
	equal(fs.lsdir(ctx.conf_dir), [ 'backups', 'kea-dhcp4.conf' ]);
});

test('check validates content without touching the file or making a backup', () => {
	equal(config.check(ctx, 'dhcp4', body(9)), { valid: true, output: 'accepted dhcp4' });
	equal(config.check(ctx, 'dhcp4', '{ broken').valid, false);
	equal(config.check(ctx, 'nope', body(9)).valid, false);
	equal(config.check(ctx, 'dhcp4', null).valid, false);
	equal(fs.readfile(file), body(2));
	equal(backups(), [ '20261111T163833Z' ]);
	equal(fs.lsdir(ctx.conf_dir), [ 'backups', 'kea-dhcp4.conf' ]);
});

test('save refuses unknown names and non-string content', () => {
	equal(config.save(ctx, '../x', body(1)), { result: false, error: 'invalid config name' });
	equal(config.save(ctx, 'dhcp4', null), { result: false, error: 'invalid config content' });
	equal(config.save(ctx, 'dhcp4', { a: 1 }), { result: false, error: 'invalid config content' });
});

test('backups made in the same second get a sequence number', () => {
	config.save(ctx, 'dhcp4', body(3));
	config.save(ctx, 'dhcp4', body(4));

	equal(backups(), [ '20261111T163833Z_3', '20261111T163833Z_2', '20261111T163833Z' ]);
	equal(fs.readfile(ctx.backup_dir + '/kea-dhcp4.20261111T163833Z_3.conf'), body(3));
});

test('list_backups reports sizes and refuses unknown names', () => {
	let listed = config.list_backups(ctx, 'dhcp4');

	equal(listed.result, true);
	equal(listed.items[0], { id: '20261111T163833Z_3', size: length(body(3)) });
	equal(config.list_backups(ctx, 'nope'), { result: false, error: 'invalid config name' });
});

test('backup ids are validated strictly', () => {
	for (let id in [ '20261111T163833Z', '20261111T163833Z_12' ])
		equal(config.valid_backup_id(id), true, id);

	for (let id in [ '', '../../etc/passwd', '20261111T163833Z/..', '20261111T163833', 'x', null, 5,
	                 '20261111T163833Z_', '20261111T163833Z_x', ' 20261111T163833Z' ])
		equal(config.valid_backup_id(id), false, `${id}`);
});

test('restore puts a backup back and backs up the replaced file', () => {
	now += 60;

	let restored = config.restore(ctx, 'dhcp4', '20261111T163833Z');

	equal(restored, { result: true, path: file, restored: '20261111T163833Z', backup: '20261111T163933Z', warnings: [] });
	equal(fs.readfile(file), body(1));
	equal(fs.readfile(ctx.backup_dir + '/kea-dhcp4.20261111T163933Z.conf'), body(4));
});

test('restore refuses malformed, unknown and invalid backups', () => {
	equal(config.restore(ctx, 'nope', '20261111T163833Z').error, 'invalid config name');
	equal(config.restore(ctx, 'dhcp4', '../../etc/passwd').error, 'invalid backup id');
	equal(config.restore(ctx, 'dhcp4', '20991231T235959Z').error, 'backup does not exist');

	fs.writefile(ctx.backup_dir + '/kea-dhcp4.20000101T000000Z.conf', 'not json');

	let refused = config.restore(ctx, 'dhcp4', '20000101T000000Z');

	equal(refused.result, false);
	equal(refused.error, 'backup failed validation');
	equal(fs.readfile(file), body(1));

	fs.unlink(ctx.backup_dir + '/kea-dhcp4.20000101T000000Z.conf');
});

test('only the newest backups are kept, ordered across the _9/_10 boundary', () => {
	now += 60;

	for (let n = 100; n < 114; n++)
		equal(config.save(ctx, 'dhcp4', body(n)).result, true);

	let ids = backups();

	equal(length(ids), ctx.backup_keep);
	equal(ids[0], '20261111T164033Z_14');
	equal(ids[9], '20261111T164033Z_5');
	equal(fs.readfile(ctx.backup_dir + '/kea-dhcp4.' + ids[0] + '.conf'), body(112));
});

test('backups of one config do not touch those of another', () => {
	config.save(ctx, 'dhcp6', '{ "Dhcp6": {} }\n');
	config.save(ctx, 'dhcp6', '{ "Dhcp6": { "valid-lifetime": 1 } }\n');

	equal(length(config.list_backups(ctx, 'dhcp6').items), 1);
	equal(length(backups()), ctx.backup_keep);
});

test('list describes all four config files', () => {
	let items = config.list(ctx);

	equal(map(items, item => item.name), [ 'dhcp4', 'dhcp6', 'dhcp_ddns', 'ctrl_agent' ]);
	equal(items[0].exists, true);
	equal(items[0].size, length(body(113)));
	equal(items[2], {
		name: 'dhcp_ddns',
		title: 'DHCP DDNS',
		path: root + '/etc/kea/kea-dhcp-ddns.conf',
		exists: false,
		size: 0
	});
});

test('validate_all covers the control agent and reports missing parts', () => {
	fs.mkdir(root + '/sbin', 0o755);
	fs.writefile(root + '/sbin/kea-dhcp4', '#!/bin/sh\n');
	fs.chmod(root + '/sbin/kea-dhcp4', 0o755);

	let all = config.validate_all(ctx);

	equal(sort(keys(all)), [ 'ctrl_agent', 'dhcp4', 'dhcp6', 'dhcp_ddns' ]);
	equal(all.dhcp4, { config: file, installed: true, exists: true, valid: true, output: 'accepted dhcp4', warnings: [] });
	equal(all.ctrl_agent.installed, false);
	equal(all.ctrl_agent.valid, false);
	equal(all.ctrl_agent.output, 'binary or config file is missing');
});

// ---- the command line of the Kea binary ------------------------------------
//
// Stand-in binaries: shell scripts that tell how they were called.

const sbin = root + '/fake-sbin';
const real = config.context({ root, run_dir: root + '/run', sbin_dir: sbin });

function fake(name, script) {
	config.mkdir_p(sbin, 0o755);
	fs.writefile(sbin + '/' + name, '#!/bin/sh\n' + script + '\n');
	fs.chmod(sbin + '/' + name, 0o755);
}

test('the DHCP daemons are checked with their hooks loaded, the others are not', () => {
	fake('kea-dhcp4', 'echo "called with $1"');
	fake('kea-dhcp-ddns', 'echo "called with $1"');
	fs.writefile(config.path(real, 'dhcp_ddns'), '{}');

	equal(config.validate_file(real, 'dhcp4', file), { valid: true, output: 'called with -T' });
	equal(config.validate_file(real, 'dhcp_ddns', config.path(real, 'dhcp_ddns')),
		{ valid: true, output: 'called with -t' });
});

test('a Kea binary without the stricter check is asked the old way', () => {
	fake('kea-dhcp4', 'case "$1" in -t) echo checked;; *) echo "Usage: kea-dhcp4 [-v] [-t file]"; exit 1;; esac');

	equal(config.validate_file(real, 'dhcp4', file), { valid: true, output: 'checked' });
});

test('the reason a hook gives for a refusal is put first', () => {
	const log = [
		'2026-11-12 20:07:41.231 INFO  [kea-dhcp4.hooks/9166.1406] HOOKS_LIBRARY_LOADED hooks library loaded',
		'2026-11-12 20:07:41.231 ERROR [kea-dhcp4.ha-hooks/9166.1406] HA_CONFIGURATION_FAILED unsupported value for mode',
		'2026-11-12 20:07:41.232 ERROR [kea-dhcp4.dhcp4/9166.1406] DHCP4_PARSER_COMMIT_FAIL hook libraries failed to load',
		'2026-11-12 20:07:41.232 ERROR [kea-dhcp4.dhcp4/9166.1406] DHCP4_PARSER_COMMIT_FAIL hook libraries failed to load',
		'Error encountered: One or more hook libraries failed to load',
		'Usage: kea-dhcp4 -[v|V|W|X] [-d] [-{c|t|T} cfgfile]',
		'  -T file: check the configuration file doing hooks load and extra checks and exit'
	];

	equal(config.error_lines(join('\n', log)), [
		'HA_CONFIGURATION_FAILED unsupported value for mode',
		'DHCP4_PARSER_COMMIT_FAIL hook libraries failed to load'
	]);
	equal(config.error_lines('no log lines here'), []);
	equal(config.error_lines(null), []);

	fs.writefile(root + '/kea.log', join('\n', log) + '\n');
	fake('kea-dhcp4', 'cat ' + config.shellquote(root + '/kea.log') + '; exit 1');

	let check = config.validate_file(real, 'dhcp4', file);

	equal(check.valid, false);
	equal(split(check.output, '\n')[0], 'HA_CONFIGURATION_FAILED unsupported value for mode');
	equal(split(check.output, '\n')[2], '', 'a blank line separates the reasons from the full output');
	equal(split(check.output, '\n')[3], log[0]);
});

// ---- what the check of the Kea binary does not see -------------------------
//
// The cases are the ones measured with Kea 3.0.4: each of the refused names
// below passed "kea-dhcp4 -t" and "-T" and stopped the daemon at start.

const dhcp4 = members => sprintf('{ "Dhcp4": { %s } }', members);
const lease = name => dhcp4(sprintf('"lease-database": { "type": "memfile", "name": "%s" }', name));
const logger = output => dhcp4(sprintf(
	'"loggers": [ { "name": "kea-dhcp4", "output-options": [ { "output": "%s" } ] } ]', output));

test('a lease file outside the lease directory is reported', () => {
	for (let name in [ '/tmp/kea-leases4.csv', '/var/lib/kea/sub/x.csv', 'sub/x.csv', './x.csv',
	                   '/var/lib/kea//x.csv', '/var/lib/../lib/kea/x.csv', '/var/lib/kea/' ])
		equal(config.warnings(ctx, 'dhcp4', lease(name)),
			[ { code: 'lease-path', effect: 'no-start', value: name, directory: '/var/lib/kea' } ], name);

	equal(config.warnings(ctx, 'dhcp6',
		'{ "Dhcp6": { "lease-database": { "name": "/tmp/x6.csv" } } }'),
		[ { code: 'lease-path', effect: 'no-start', value: '/tmp/x6.csv', directory: '/var/lib/kea' } ],
		'memfile is the type when none is named');
});

test('a lease file Kea starts with is not reported', () => {
	for (let name in [ 'other4.csv', '/var/lib/kea/other4.csv' ])
		equal(config.warnings(ctx, 'dhcp4', lease(name)), [], name);

	equal(config.warnings(ctx, 'dhcp4', dhcp4('"lease-database": { "type": "memfile" }')), []);
	equal(config.warnings(ctx, 'dhcp4', dhcp4('"valid-lifetime": 600')), []);
	equal(config.warnings(ctx, 'dhcp4', dhcp4(
		'"lease-database": { "type": "memfile", "persist": false, "name": "/tmp/x.csv" }')), [],
		'the name is not used when the leases are not written');
});

test('a log file outside the log directory is reported with its logger', () => {
	for (let output in [ '/tmp/kea.log', '/var/log/kea/sub/x.log', 'sub/x.log', '/var/log/kea//x.log' ])
		equal(config.warnings(ctx, 'dhcp4', logger(output)),
			[ { code: 'log-path', effect: 'no-start', value: output, logger: 'kea-dhcp4', directory: '/var/log/kea' } ], output);

	for (let output in [ 'kea-dhcp4.log', '/var/log/kea/kea-dhcp4.log', 'syslog', 'syslog:kea4', 'stdout', 'stderr' ])
		equal(config.warnings(ctx, 'dhcp4', logger(output)), [], output);

	equal(length(config.warnings(ctx, 'dhcp4', dhcp4(
		'"loggers": [ { "name": "a", "output_options": [ { "output": "/tmp/a.log" }, { "output": "syslog" } ] },' +
		' { "name": "b", "output-options": [ { "output": "/tmp/b.log" } ] } ],' +
		' "lease-database": { "name": "/tmp/x.csv" }'))), 3,
		'both spellings of the option list, every logger, and the lease file');
});

test('only the DHCP daemons are checked, and only files that can be read', () => {
	// kea-dhcp-ddns and kea-ctrl-agent refuse such a log file in their check.
	equal(config.warnings(ctx, 'dhcp_ddns',
		'{ "DhcpDdns": { "loggers": [ { "name": "x", "output-options": [ { "output": "/tmp/x.log" } ] } ] } }'), []);
	equal(config.warnings(ctx, 'ctrl_agent',
		'{ "Control-agent": { "loggers": [ { "name": "x", "output-options": [ { "output": "/tmp/x.log" } ] } ] } }'), []);
	equal(config.warnings(ctx, 'dhcp4', 'not json'), []);
	equal(config.warnings(ctx, 'dhcp4', null), []);
	equal(config.warnings(ctx, 'dhcp4', '{ "Dhcp6": { "lease-database": { "name": "/tmp/x.csv" } } }'), []);
	equal(config.warnings(ctx, 'nope', lease('/tmp/x.csv')), []);
	equal(length(config.warnings(ctx, 'dhcp4',
		'// a comment\n{ "Dhcp4": { /* another */ "lease-database": { "name": "/tmp/x.csv" } } }\n')), 1,
		'comments do not hide the setting');
});

test('interfaces to listen on without retries for the sockets are reported', () => {
	const listen = members => dhcp4(sprintf('"interfaces-config": { %s }', members));
	const expected = value => [ { code: 'socket-retries', effect: 'no-listen', value } ];

	equal(config.warnings(ctx, 'dhcp4', listen('"interfaces": [ "br-lan" ]')), expected('br-lan'));
	equal(config.warnings(ctx, 'dhcp4', listen('"interfaces": [ "br-lan", "eth1/10.0.0.1" ]')),
		expected('br-lan, eth1/10.0.0.1'));
	equal(config.warnings(ctx, 'dhcp4', listen('"interfaces": [ "*" ]')), expected('*'));
	equal(config.warnings(ctx, 'dhcp4',
		listen('"interfaces": [ "br-lan" ], "service-sockets-max-retries": 0')), expected('br-lan'),
		'no retries is what Kea does without the parameter');
	equal(config.warnings(ctx, 'dhcp6',
		'{ "Dhcp6": { "interfaces-config": { "interfaces": [ "br-lan" ] } } }'), expected('br-lan'));

	equal(config.warnings(ctx, 'dhcp4',
		listen('"interfaces": [ "br-lan" ], "service-sockets-max-retries": 60')), []);
	equal(config.warnings(ctx, 'dhcp4', listen('"interfaces": [ ]')), [],
		'the file shipped with Kea listens on nothing');
	equal(config.warnings(ctx, 'dhcp4', dhcp4('"valid-lifetime": 600')), []);
	equal(config.warnings(ctx, 'dhcp_ddns',
		'{ "DhcpDdns": { "interfaces-config": { "interfaces": [ "br-lan" ] } } }'), []);
});

test('a peer URL without a port is reported: the pair cannot meet', () => {
	const pair = urls => dhcp4(sprintf(
		'"hooks-libraries": [ { "library": "/usr/lib/kea/hooks/libdhcp_lease_cmds.so" },' +
		' { "library": "/usr/lib/kea/hooks/libdhcp_ha.so", "parameters": { "high-availability": [ {' +
		' "this-server-name": "a", "mode": "hot-standby", "peers": [' +
		' { "name": "a", "url": "%s", "role": "primary" }, { "name": "b", "url": "%s", "role": "standby" } ] } ] } } ]',
		urls[0], urls[1]));
	const expected = (url, peer) => ({ code: 'ha-url-port', effect: 'no-pair', value: url, peer });

	equal(config.warnings(ctx, 'dhcp4', pair([ 'http://192.168.1.1/', 'http://192.168.1.2/' ])),
		[ expected('http://192.168.1.1/', 'a'), expected('http://192.168.1.2/', 'b') ]);
	equal(config.warnings(ctx, 'dhcp4', pair([ 'http://192.168.1.1:8001/', 'http://192.168.1.2' ])),
		[ expected('http://192.168.1.2', 'b') ]);
	equal(config.warnings(ctx, 'dhcp4', pair([ 'http://[fd00::1]/', 'http://192.168.1.2:0/' ])),
		[ expected('http://[fd00::1]/', 'a'), expected('http://192.168.1.2:0/', 'b') ]);

	equal(config.warnings(ctx, 'dhcp4', pair([ 'http://192.168.1.1:8001/', 'http://192.168.1.2:8001/' ])), []);
	equal(config.warnings(ctx, 'dhcp4', pair([ 'http://[fd00::1]:8002/', 'https://192.168.1.2:8443/kea' ])), []);
	equal(config.warnings(ctx, 'dhcp4', dhcp4(
		'"hooks-libraries": [ { "library": "/usr/lib/kea/hooks/libdhcp_other.so",' +
		' "parameters": { "high-availability": [ { "peers": [ { "name": "x", "url": "http://10.0.0.1/" } ] } ] } } ]')), [],
		'only the high availability hook is looked at');
});

test('the control socket of a daemon is found in its configuration', () => {
	const socket = members => dhcp4(members);

	equal(config.control_socket(ctx, 'dhcp4',
		socket('"control-socket": { "socket-type": "unix", "socket-name": "kea4-ctrl-socket" }')),
		root + '/run/kea4-ctrl-socket', 'a name without a directory is in the runtime directory');
	equal(config.control_socket(ctx, 'dhcp4',
		socket('"control-socket": { "socket-type": "unix", "socket-name": "/var/run/kea/x" }')),
		'/var/run/kea/x');
	equal(config.control_socket(ctx, 'dhcp4', socket(
		'"control-sockets": [ { "socket-type": "http", "socket-address": "127.0.0.1" },' +
		' { "socket-type": "unix", "socket-name": "second" } ]')),
		root + '/run/second', 'the list form, and only a socket of the kind that can be opened here');
	equal(config.control_socket(ctx, 'dhcp_ddns',
		'{ "DhcpDdns": { "control-socket": { "socket-name": "kea-ddns-ctrl-socket" } } }'),
		root + '/run/kea-ddns-ctrl-socket');
	equal(config.control_socket(ctx, 'dhcp4', socket('"valid-lifetime": 600')), null);
	equal(config.control_socket(ctx, 'dhcp4', socket('"control-socket": { "socket-type": "unix" }')), null);
	equal(config.control_socket(ctx, 'dhcp4', 'not json'), null);
});

test('of thousands of warnings of a kind the first ones are told, and how many more there are', () => {
	let subnets = map(split(sprintf('%60s', ''), ''), (all, i) => ({ id: i + 1, subnet: `10.1.${i}.0/24`, interface: 'eth9' }));
	let found = config.warnings(ctx, 'dhcp4', sprintf('%J', { Dhcp4: { 'interfaces-config': { interfaces: [ 'eth0' ], 'service-sockets-max-retries': 5 },
		'lease-database': { type: 'memfile', name: '/tmp/x.csv' }, subnet4: subnets } }));

	equal([ length(found), found[0].code, found[1].value, found[50].value ], [ 52, 'lease-path', '10.1.0.0/24', '10.1.49.0/24' ]);
	equal(found[51], { code: 'more', effect: 'no-listen', value: 10 });
});

test('what keeps Kea from starting is found in a text that only Kea can read, too', () => {
	let kinds = text => map(config.warnings(ctx, 'dhcp4', text), item => item.code);
	let file = ctx.conf_dir + '/subnets.json', big = ctx.conf_dir + '/big.json', other = ctx.conf_dir + '/other.json';
	let bad = '"lease-database": { "type": "memfile", "name": "/tmp/x.csv" }', good = '"lease-database": { "type": "memfile" }';
	let log = '"loggers": [ { "name": "kea-dhcp4", "output-options": [ { "output": "/tmp/x.log" } ] } ]';
	let subnets = join(',\n', map(split(sprintf('%0200d', 0), ''), (c, i) => `{ "id": ${i + 1}, "subnet": "10.0.${i}.0/24" }`));

	fs.writefile(file, '[ { "id": 1, "subnet": "192.0.2.0/24", "interface": "eth9" } ]');
	fs.writefile(big, `[ ${subnets} ]`);
	fs.writefile(other, `${bad}, ${log}, "user-context": { "x": "${sprintf('%05000d', 0)}" }`);

	for (let row in [
		// With each of these the JSON reader gives up.
		[ `{ "Dhcp4": { ${bad}, "subnet4": <?include "${file}"?> } }`, [ 'lease-path' ] ],
		[ `{ "Dhcp4": { ${bad}, "subnet4": <?include "${big}"?>, ${log} } }`, [ 'lease-path', 'log-path' ] ],
		[ `{ "Dhcp4": { ${bad}, "subnet4": [],, } }`, [ 'lease-path' ] ],
		[ `{ "Dhcp4": { ${bad}, "t1-percent": .5 } }`, [ 'lease-path' ] ],
		// The setting itself stands in the other file, which is a large one.
		[ `{ "Dhcp4": { <?include "${other}"?> } }`, [ 'lease-path', 'log-path' ] ],
		// In a comment, or as a text, it is no setting.
		[ `{ "Dhcp4": { /* ${bad} */ ${good}, "subnet4": <?include "${file}"?> } }`, [] ],
		[ `{ "Dhcp4": { ${good}, "comment": "\\"lease-database\\": { \\"name\\": \\"/tmp/x\\" }", "t1-percent": .5 } }`, [] ],
		// Nothing is told of the rest, which may stand in a file that was left out here.
		[ `{ "Dhcp4": { "interfaces-config": { "interfaces": [ "eth0" ] }, ${good}, "subnet4": <?include "${file}"?> } }`, [] ],
		// What Kea refuses, or what is there not at all
		[ `{ "Dhcp4": { ${bad}, "subnet4": [ }`, [] ], [ `{ "Dhcp4": <?include "/none"?> }`, [] ], [ '', [] ], [ null, [] ] ])
		equal([ row[0], kinds(row[0]) ], row);

	// A piece of the setting in a large file, whose comments are none of it
	let filler = sprintf('/* %05000d "persist": true */ // "x"\n# "y"\n', 0), piece = ctx.conf_dir + '/piece.json';
	let nested = ctx.conf_dir + '/nested.json', setting = ctx.conf_dir + '/setting.json';

	fs.writefile(nested, '{ "id": 2 } // <?include "/none"?>\n');
	fs.writefile(setting, '# where the leases are\n"name": "/tmp/x.csv"');

	for (let row in [
		[ `"lease-database": <?include "${piece}"?>`, '{ "name": "/tmp/x.csv" }', [ 'lease-path' ] ],
		[ `"lease-database": { <?include "${piece}"?> "name": "/tmp/x.csv" }`, '"persist": false,', [] ],
		[ `"lease-database": { "name": <?include "${piece}"?> }`, '"/tmp/x.csv"', [ 'lease-path' ] ],
		[ `${bad}, "comment": "<?xml, <?include \\"${piece}\\"?>", "subnet4": <?include "${piece}"?>`, '[]', [ 'lease-path' ] ],
		[ `${bad}, "subnet4": [ <?include "${piece}"?>, <?include "${piece}"?> ] // <?include "/none"?>`, '{ "id": 1 }', [ 'lease-path' ] ],
		// The included file includes another one, before and behind something of its own.
		[ `${bad}, "subnet4": <?include "${piece}"?>`, `[ { "id": 1 }, <?include "${nested}"?>, { "id": 3 } ]`, [ 'lease-path' ] ],
		[ `"lease-database": <?include "${piece}"?>`, `{ "type": "memfile", <?include "${setting}"?> }`, [ 'lease-path' ] ],
		// It includes itself, which Kea refuses.
		[ `${bad}, "subnet4": <?include "${piece}"?>`, `<?include "${piece}"?>`, [] ] ]) {
		fs.writefile(piece, filler + row[1]);
		equal([ row[0], kinds(`{ "Dhcp4": { ${row[0]}\n } }`) ], [ row[0], row[2] ]);
	}

	equal(config.warnings(ctx, 'dhcp4', `{ "Dhcp4": { <?include "${other}"?> } }`)[1].logger, 'kea-dhcp4');

	// However long the text is, and what looks like that in a string stays as it is.
	for (let more in [ '"subnet4": [],,', '"subnet4": [ { "id": 1 }, , { "id": 2 },, ],', '"t1-percent": .5,', '"t1-percent": +.5e+0,' ])
		equal([ more, kinds(`{ "Dhcp4": { ${bad}, ${more} "user-context": { "x": "${sprintf('%070000d', 0)}" } } }`) ], [ more, [ 'lease-path' ] ]);

	equal(config.warnings(ctx, 'dhcp4', `{ "Dhcp4": { "lease-database": { "name": "/tmp/a,,b\\\"+5,,.5\\\\" },, "t1-percent": .5 } }`)[0].value,
		'/tmp/a,,b"+5,,.5\\');

	fs.unlink(piece);

	equal(config.warnings(ctx, 'dhcp4', `{ "Dhcp4": { ${bad}, "t1-percent": .5 } }`, true), [], 'not when it is to be quick');
	equal(length(config.warnings(ctx, 'dhcp4', `{ "Dhcp4": { ${bad} } }`, true)), 1);

	for (let path in [ file, big, other ])
		fs.unlink(path);
});

test('save, read and validate_all pass the warnings on; nothing is refused for them', () => {
	let before = fs.readfile(file);
	let saved = config.save(ctx, 'dhcp4', lease('/tmp/x.csv'));
	let expected = [ { code: 'lease-path', effect: 'no-start', value: '/tmp/x.csv', directory: '/var/lib/kea' } ];

	equal(saved.result, true);
	equal(saved.warnings, expected);
	equal(fs.readfile(file), lease('/tmp/x.csv'));
	equal(config.read(ctx, 'dhcp4').warnings, expected);
	equal(config.validate_all(ctx).dhcp4.warnings, expected);
	equal(config.save(ctx, 'dhcp4', before).warnings, []);
});

test('where the loggers write', () => {
	equal(config.log_outputs(ctx, 'dhcp4', dhcp4('"valid-lifetime": 600')),
		[ { output: 'stdout', kind: 'console' } ], 'without loggers Kea prints');
	equal(config.log_outputs(ctx, 'dhcp4', logger('syslog')), [ { output: 'syslog', kind: 'syslog' } ]);
	equal(config.log_outputs(ctx, 'dhcp4', logger('syslog:kea4')), [ { output: 'syslog:kea4', kind: 'syslog' } ]);
	equal(config.log_outputs(ctx, 'dhcp4', logger('stderr')), [ { output: 'stderr', kind: 'console' } ]);
	equal(config.log_outputs(ctx, 'dhcp4', 'not json'), []);

	// As in the files shipped with Kea: a name without a directory, and
	// OpenWrt has no /var/log/kea.
	equal(config.log_outputs(ctx, 'dhcp4', logger('kea-dhcp4.log')),
		[ { output: 'kea-dhcp4.log', kind: 'file', path: '/var/log/kea/kea-dhcp4.log', lost: true } ]);
	equal(config.log_outputs(ctx, 'dhcp_ddns',
		'{ "DhcpDdns": { "loggers": [ { "name": "x", "output-options": [ { "output": "kea-ddns.log" } ] } ] } }'),
		[ { output: 'kea-ddns.log', kind: 'file', path: '/var/log/kea/kea-ddns.log', lost: true } ]);

	config.mkdir_p(root + '/var/log/kea', 0o755);

	equal(config.log_outputs(ctx, 'dhcp4', logger('kea-dhcp4.log'))[0].lost, false);
	equal(config.log_outputs(ctx, 'dhcp4', logger('/var/log/kea/x.log')),
		[ { output: '/var/log/kea/x.log', kind: 'file', path: '/var/log/kea/x.log', lost: false } ]);
	equal(config.log_outputs(ctx, 'dhcp4', logger('/tmp/x.log')),
		[ { output: '/tmp/x.log', kind: 'file', path: '/tmp/x.log', lost: false } ],
		'a file elsewhere is a matter for start_warnings');
	equal(map(config.log_outputs(ctx, 'dhcp4', dhcp4(
		'"loggers": [ { "name": "a", "output-options": [ { "output": "syslog" }, { "output": "a.log" } ] },' +
		' { "name": "b", "output-options": [ { "output": "syslog" } ] } ]')), item => item.output),
		[ 'syslog', 'a.log' ], 'each output once');
});

/* ---- a subnet on an interface Kea does not listen on ---------------------- */

test('a subnet bound to an interface that interfaces-config does not list is warned about', () => {
	const conf = (interfaces, extra) => sprintf('{ "Dhcp4": { "interfaces-config": { "interfaces": %J, "service-sockets-max-retries": 60 }, ' +
		'"subnet4": [ { "id": 1, "subnet": "10.1.7.0/24", "interface": "bond0.7" }, { "id": 2, "subnet": "10.9.0.0/24" } ]%s } }',
		interfaces, extra ?? '');
	const warned = (interfaces, extra) => filter(config.warnings(ctx, 'dhcp4', conf(interfaces, extra)), w => w.code == 'subnet-interface');

	// As on a real router: a subnet on bond0.7, and an empty list.
	equal(warned([]), [ { code: 'subnet-interface', effect: 'no-listen', value: '10.1.7.0/24', interface: 'bond0.7' } ]);
	equal(warned([ 'br-lan' ]), [ { code: 'subnet-interface', effect: 'no-listen', value: '10.1.7.0/24', interface: 'bond0.7' } ]);
	equal(warned([ 'bond0.7' ]), []);
	equal(warned([ 'bond0.7/10.1.7.1' ]), [], 'a device with an address');
	equal(warned([ '*' ]), [], 'every interface');
	equal(warned([ 'bond0.7' ], ', "shared-networks": [ { "name": "x", "interface": "eth5", "subnet4": [ { "id": 3, "subnet": "10.5.0.0/24" } ] } ]'),
		[ { code: 'subnet-interface', effect: 'no-listen', value: '10.5.0.0/24', interface: 'eth5' } ], 'the interface of a shared network');
});

/* ---- secrets, includes and scripts ---------------------------------------- */

const DDNS = '{\n' +
	'\t// the key the DNS server knows\n' +
	'\t"DhcpDdns": {\n' +
	'\t\t"tsig-keys": [ { "name": "k", "algorithm": "HMAC-SHA256", "secret": "c2VjcmV0" } ],\n' +
	'\t\t"hooks-libraries": [ { "library": "x", "parameters": { "basic-auth-password" : "p\\"w", "password-file": "/etc/kea/pw" } } ],\n' +
	'\t\t"user-context": { "password-hint": "none", "secretary": "x" }\n' +
	'\t}\n' +
	'}\n';

test('a reader gets the passwords and secrets of a file masked, and no comment', () => {
	let masked = config.mask_secrets(DDNS);

	equal([ masked.masked, masked.withheld ], [ 5, false ]);
	ok(index(masked.content, '"secret": "' + config.MASK + '"') > 0, 'the TSIG secret');
	ok(index(masked.content, '"basic-auth-password" : "' + config.MASK + '"') > 0, 'with the space before the colon kept');
	ok(index(masked.content, '"password-file": "/etc/kea/pw"') > 0, 'a path to a secret stays');
	ok(index(masked.content, '"password-hint": "' + config.MASK + '"') > 0 && index(masked.content, '"secretary": "' + config.MASK + '"') > 0,
		'any other name with the word in it may mean one');
	equal(index(masked.content, 'the key the DNS server knows'), -1, 'nobody can tell what is in a comment');
	ok(index(masked.content, '// [hidden]\n') > 0);
	equal(length(split(masked.content, '\n')), length(split(DDNS, '\n')), 'every line keeps its number');
	equal(index(masked.content, 'c2VjcmV0'), -1);

	fs.writefile(config.path(ctx, 'dhcp_ddns'), DDNS);

	let reply = config.read_masked(ctx, 'dhcp_ddns');

	equal(reply.masked, 5);
	equal(index(reply.content, 'c2VjcmV0'), -1);
	equal(config.read(ctx, 'dhcp_ddns').content, DDNS, 'a writer reads the file as it is');
	fs.unlink(config.path(ctx, 'dhcp_ddns'));
});

test('a text with a masked secret is not written back', () => {
	let before = fs.readfile(file);
	let masked = config.mask_secrets(DDNS).content;

	equal(config.forbidden(ctx, 'dhcp_ddns', masked),
		'a secret in this text is masked; open the page with write access to change the file');
	equal(config.forbidden(ctx, 'dhcp_ddns', DDNS), null);
	equal(config.save(ctx, 'dhcp4', '{ "Dhcp4": { "user-context": { "password": "' + config.MASK + '" } } }').error,
		'refused: a secret in this text is masked; open the page with write access to change the file');
	equal(fs.readfile(file), before, 'nothing was written');

	// Also when only a comment was hidden, or the password of a URL
	for (let text in [ '{ "a": 1 // the password was Real99\n }', '{ "a": 1 # secret: Real99\n }', '{ /*\n * password\n * Real99\n */ "a": 1 }',
		'{ "url": "http://admin:Real99@10.0.0.1:8001/" }' ]) {
		let found = config.mask_secrets(text).content;

		equal([ index(found, 'Real99'), match(config.forbidden(ctx, 'dhcp4', found), /masked/) != null ], [ -1, true ], found);
		equal(config.forbidden(ctx, 'dhcp4', text), null, text);
	}

	// Stars that are only there for the looks, and a word that is not alone
	for (let row in [ '/* "password": "x" */\n/********* pools *********/', '// "password": "x"\n/********\n * pools\n ********/',
		'// the password: see\n// ******** pools', '/*\n * "basic-auth-password": "x"\n * ********\n */', '// Note: "password" for HA\n// ********',
		'// "password": "********"', '// a [hidden] pool' ])
		equal(config.forbidden(ctx, 'dhcp4', `{ ${row}\n "a": 1 }`), null, row);
});

// Kea's lexer allows comments between a name and its colon, and escapes in
// a name; a secret written so is a secret all the same.
test('a secret is masked also behind comments and escapes', () => {
	let text = '{ "DhcpDdns": { "tsig-keys": [ {\n' +
		'\t"name": "k",\n' +
		'\t"secret" /* the key */ : "c2VjcmV0",\n' +
		'\t"\\u0070assword": # the name is escaped\n\t\t"hunter2",\n' +
		'\t"user-password"\n\t// a line comment\n\t: "p4ss",\n' +
		'\t"comment": "\\"password\\": text in a value is not a member"\n' +
		'} ] } }\n' +
		'// "password": "old-one", left in a comment\n';
	let masked = config.mask_secrets(text);

	equal(masked.content, '{ "DhcpDdns": { "tsig-keys": [ {\n' +
		'\t"name": "k",\n' +
		'\t"secret" /* [hidden] */ : "********",\n' +
		'\t"\\u0070assword": # [hidden]\n\t\t"********",\n' +
		'\t"user-password"\n\t// [hidden]\n\t: "********",\n' +
		'\t"comment": "\\"password\\": text in a value is not a member"\n' +
		'} ] } }\n' +
		'// [hidden]\n');
	equal(masked.masked, 7);
	equal(config.mask_secrets(masked.content), { content: masked.content, masked: 0, withheld: false }, 'once');
	equal(config.forbidden(ctx, 'dhcp_ddns', masked.content),
		'a secret in this text is masked; open the page with write access to change the file');
	equal(config.forbidden(ctx, 'dhcp_ddns', text), null);
});

test('a value that is no string is a secret as well', () => {
	for (let row in [
		[ '{ "password": 12345, "a": 1 }', '{ "password": "********", "a": 1 }' ],
		[ '{ "password": -1.5e3 }', '{ "password": "********" }' ],
		[ '{ "password": [ "Real99", 1 ], "a": [ 1 ] }', '{ "password": "********", "a": [ 1 ] }' ],
		[ '{ "password": /* x */ { "x": "Real99", "secret": [ {} ] }, "a": 1 }', '{ "password": /* [hidden] */ "********", "a": 1 }' ],
		[ '{ "password": "", "PASSWORD": "Real99" }', '{ "password": "********", "PASSWORD": "********" }' ],
		[ '{ "password": null, "key-secret" : true, "a": 1 }', null ],
		[ '[ { "password": null }, "password", "x" ]', null ]
	])
		equal(config.mask_secrets(row[0]).content, row[1] ?? row[0], row[0]);
});

test('without a secret in it a file is shown as it is, whatever else is wrong with it', () => {
	for (let content in [ '{ "a": 1 // see "HA" tab\n }', '{ "a": 1 "b": 2 # x\n', '', '{ "a": "\\u0041" /* x', '{ "url": "http://10.0.0.1:8001/a@b" // x\n }' ])
		equal(config.mask_secrets(content), { content, masked: 0, withheld: false });
});


test('an include is allowed only of a *.json or *.conf file directly in the configuration directory', () => {
	const include = path => sprintf('{ "Dhcp4": { <?include "%s"?> } }', path);
	const refused = path => sprintf('the include of %s: only a *.json or *.conf file directly in %s can be included', path, ctx.conf_dir);

	equal(config.forbidden(ctx, 'dhcp4', include(ctx.conf_dir + '/subnets.json')), null);
	equal(config.forbidden(ctx, 'dhcp4', include(ctx.conf_dir + '/kea-dhcp6.conf')), null);

	for (let path in [ '/etc/shadow', '/tmp/x.json', ctx.conf_dir + '/kea-api-password', ctx.conf_dir + '/backups/kea-dhcp4.x.conf',
	                   ctx.conf_dir + '/../x.json', 'kea-dhcp6.conf', ctx.conf_dir + '/.hidden.json' ])
		equal(config.forbidden(ctx, 'dhcp4', include(path)), refused(path), path);

	// A link in the directory, to a file elsewhere or to nothing, and a directory.
	fs.symlink('/etc/passwd', ctx.conf_dir + '/elsewhere.json');
	fs.symlink(ctx.conf_dir + '/missing', ctx.conf_dir + '/dangling.json');
	config.mkdir_p(ctx.conf_dir + '/dir.json', 0o755);

	for (let name in [ 'elsewhere.json', 'dangling.json', 'dir.json' ])
		equal(config.forbidden(ctx, 'dhcp4', include(ctx.conf_dir + '/' + name)), refused(ctx.conf_dir + '/' + name), name);

	fs.unlink(ctx.conf_dir + '/elsewhere.json');
	fs.unlink(ctx.conf_dir + '/dangling.json');
	fs.rmdir(ctx.conf_dir + '/dir.json');

	equal(config.forbidden(ctx, 'dhcp4', '{ <?include /etc/shadow ?> }'), 'an include directive that the application cannot read');
	equal(config.forbidden(ctx, 'dhcp4', include(ctx.conf_dir + '/a.json') + include('/etc/shadow')), refused('/etc/shadow'),
		'every directive of the text is looked at');
});

test('the run_script hook may run a script of Kea\'s script directory only', () => {
	const hook = script => sprintf('{ "Dhcp4": { "hooks-libraries": [ { "library": "/usr/lib/kea/hooks/libdhcp_run_script.so", "parameters": { "name": %J } } ] } }', script);
	const refused = 'the script of the run_script hook: Kea runs scripts from /usr/share/kea/scripts only';

	equal(ctx.scripts_dir, '/usr/share/kea/scripts');
	equal(config.forbidden(ctx, 'dhcp4', hook('/usr/share/kea/scripts/kea-dnsmasq-hosts')), null);

	for (let script in [ '/root/.ssh/id_rsa', '/usr/share/kea/scripts/../../../etc/shadow', '/usr/share/kea/scripts/sub/x',
	                     '/usr/share/kea/scriptsX/y', 'kea-dnsmasq-hosts', null ])
		equal(config.forbidden(ctx, 'dhcp4', hook(script)), refused, `${script}`);

	equal(config.forbidden(ctx, 'dhcp4', '{ "Dhcp4": { "hooks-libraries": [ { "library": "libdhcp_run_script.so" ' + "\n"),
		'the run_script hook in a file the application cannot read');
	equal(config.forbidden(ctx, 'dhcp4', hook('/root/x') + ' // other hooks are not looked at: libdhcp_ha.so'), refused);
});

// Kea's lexer (dhcp4_lexer.ll) takes "<?" for the start of a directive and
// skips blanks and line ends inside it.
test('an include is checked however Kea allows it to be written', () => {
	const refused = sprintf('the include of /etc/shadow: only a *.json or *.conf file directly in %s can be included', ctx.conf_dir);

	for (let text in [
		'{ <? include "/etc/shadow" ?> }',
		'{ <?\ninclude\t"/etc/shadow"\r\n?> }',
		'{ <?include"/etc/shadow"?> }',
		'{ "Dhcp4": {} } // <? include "/etc/shadow" ?> also in a comment'
	])
		equal(config.forbidden(ctx, 'dhcp4', text), refused, text);

	equal(config.forbidden(ctx, 'dhcp4', sprintf('{ "Dhcp4": { <? include "%s/a.json" ?> } }', ctx.conf_dir)), null);
	equal(config.forbidden(ctx, 'dhcp4', '{ <? inclde "/etc/kea/a.json" ?> }'), 'an include directive that the application cannot read');
	equal(config.forbidden(ctx, 'dhcp4', '{ "Dhcp4": { "comment": "<?" } }'), 'an include directive that the application cannot read',
		'any "<?" is taken for a directive');
});

test('an escape does not hide the run_script hook', () => {
	const hook = '{ "library": "/usr/lib/kea/hooks/libdhcp_run_scr\\u0069pt.so", "parameters": { "name": "/root/x" } }';

	equal(config.forbidden(ctx, 'dhcp4', '{ "Dhcp4": { "hooks-libraries": [ ' + hook + ' ] } }'),
		'the script of the run_script hook: Kea runs scripts from /usr/share/kea/scripts only', 'in a text that parses');
	equal(config.forbidden(ctx, 'dhcp4', sprintf('{ "Dhcp4": { <?include "%s/a.json"?>, "hooks-libraries": [ %s ] } }', ctx.conf_dir, hook)),
		'the run_script hook in a file the application cannot read', 'in a text with an include');
});

// Kea trims blanks, tabs and line ends off the path of a hook library
// (PathChecker::validatePath() in Kea 3.0.4).
test('a blank around the path of the library does not hide the run_script hook', () => {
	const refused = 'the script of the run_script hook: Kea runs scripts from /usr/share/kea/scripts only';

	for (let library in [ '/usr/lib/kea/hooks/libdhcp_run_script.so ', '\t/usr/lib/kea/hooks/libdhcp_run_script.so\n',
	                      '/usr/lib/kea/hooks/libdhcp_run_script.so\\u0020' ])
		equal(config.forbidden(ctx, 'dhcp4', sprintf('{ "Dhcp4": { "hooks-libraries": [ { "library": "%s", "parameters": { "name": "/etc/shadow" } } ] } }',
			replace(replace(library, '\t', '\\t'), '\n', '\\n'))), refused, library);
});

// Kea's check and log quote what they could not read, as it is written:
// "Bad escape in "hunter\q2"".
test('what Kea quotes from the files reaches a reader masked', () => {
	let echo = config.context({ ...ctx, validator: (name, file) => ({ valid: false, output: 'Bad escape in ' + fs.readfile(file) }) });
	let ddns = config.path(ctx, 'dhcp_ddns');
	let before = fs.readfile(ddns);
	let extra = ctx.conf_dir + '/peers.json';

	fs.writefile(ddns, '{ "DhcpDdns": { "tsig-keys": [ { "name": "k", "secret": "hunter\\q2" } ], "user-context": { "password": "top\\u0073ecret" } } }');
	fs.writefile(extra, '"basic-auth-password": "included-pw"');

	let reply = config.read_masked(echo, 'dhcp_ddns');

	equal(index(reply.validation, 'hunter'), -1, 'as written');
	equal(reply.validation, 'the file has an error [hidden]', 'with a wrong escape a file is not in order');
	equal(index(config.validate_all(echo).dhcp_ddns.output, 'hunter'), -1, 'in validate');
	equal(config.mask_known(ctx, 'a line with hunter\\q2, top\\u0073ecret, topsecret and included-pw'),
		sprintf('a line with %s, %s, %s and %s', config.MASK, config.MASK, config.MASK, config.MASK),
		'as written, as read, and from a file it may include');
	equal(config.mask_known(ctx, null), null);

	fs.writefile(ddns, '{ "DhcpDdns": { "tsig-keys": [ { "name": "k", "secret": "hunter\\t2" } ] } }');
	fs.writefile(extra, '{ "basic-auth-password": "included-pw" }');
	equal(config.read_masked(echo, 'dhcp_ddns').validation,
		'the file has an error [hidden]', 'nor from one that is in order');

	fs.unlink(extra);

	if (before == null)
		fs.unlink(ddns);
	else
		fs.writefile(ddns, before);
});

/* ---- the lock around changes of a file ------------------------------------ */

test('the lock is taken for a save and given back afterwards', () => {
	equal(ctx.lock_file, root + '/var/run/luci-app-kea/config.lock');

	let inner = null;

	equal(config.locked(ctx, () => {
		// Inside, another holder is refused at once.
		let other = fs.open(ctx.lock_file, 'a');

		inner = other.lock('xn');
		other.close();

		// A call from inside runs at once: the lock belongs to the process.
		return config.locked(ctx, () => 'nested');
	}), 'nested');

	equal(inner, null, 'the lock was held');

	let after = fs.open(ctx.lock_file, 'a');

	equal(after.lock('xn'), true, 'and given back');
	after.lock('u');
	after.close();
});

// In a directory anyone can write to, another user could take the lock
// first or put a pipe in its place.
test('the lock is kept in a directory only its owner can change', () => {
	equal(mode(root + '/var/run/luci-app-kea'), '700', 'made for its owner alone');

	config.mkdir_p(root + '/var/shared', 0o755);
	fs.chmod(root + '/var/shared', 0o1777);
	fs.symlink(root + '/var/run/luci-app-kea', root + '/var/linked');

	for (let dir in [ root + '/var/shared', root + '/var/linked' ])
		equal(config.locked(config.context({ ...ctx, lock_file: dir + '/config.lock' }), () => 'held'),
			{ result: false, error: 'the lock directory ' + dir + ' is not a directory only its owner can change' }, dir);
});

test('a save waits for another holder of the lock, and gives up', () => {
	let hasty = config.context({ ...ctx, lock_wait: 300 });
	let holder = fs.open(ctx.lock_file, 'a');
	let before = fs.readfile(file);

	equal(holder.lock('x'), true);

	let result = config.save(hasty, 'dhcp4', body(9000));

	holder.lock('u');
	holder.close();

	equal(result, { result: false, error: 'another change of the Kea configuration is in progress' });
	equal(fs.readfile(file), before, 'nothing was written');
	equal(config.save(hasty, 'dhcp4', body(9000)).result, true, 'it works once the lock is free');
});

test('the lock is given back when the function fails', () => {
	let failed = false;

	try {
		config.locked(ctx, () => die('broken'));
	}
	catch (e) {
		failed = index(e.message, 'broken') >= 0;
	}

	equal(failed, true, 'the error reaches the caller');

	let probe = fs.open(ctx.lock_file, 'a');

	equal(probe.lock('xn'), true);
	probe.lock('u');
	probe.close();
	equal(config.locked(ctx, () => 'again'), 'again', 'and the next call is not taken for a nested one');
});

test('write_private and mkdir_p', () => {
	equal(config.mkdir_p(root + '/a/b/c', 0o750), true);
	equal(config.mkdir_p(root + '/a/b/c', 0o750), true);
	equal(config.write_private(root + '/a/b/c/secret', 'x'), true);
	equal(mode(root + '/a/b/c/secret'), '600');
	equal(config.write_private(root + '/missing/dir/file', 'x'), false);
	equal(config.shellquote("it's"), "'it'\\''s'");
});

test('content made from an older file does not undo what came since', () => {
	config.save(ctx, 'dhcp4', body(1));

	let base = config.read(ctx, 'dhcp4').revision;

	equal(config.save(ctx, 'dhcp4', body(2), base).result, true);

	let late = config.save(ctx, 'dhcp4', body(9), base);

	equal([ late.result, late.changed ], [ false, true ]);
	equal(fs.readfile(file), body(2));

	let again = config.save(ctx, 'dhcp4', body(2), config.read(ctx, 'dhcp4').revision);

	equal(again.revision, config.revision(file));
	equal(config.save(ctx, 'dhcp4', body(2), '').result, true, 'without a base it is not looked at');
});

test('a same-size edit in place within one second invalidates a save', () => {
	let base = config.save(ctx, 'dhcp4', body(11)).revision;
	let stamp = fs.stat(file).mtime;

	fs.writefile(file, body(22));
	system('touch -d @' + stamp + ' ' + file);
	equal(config.save(ctx, 'dhcp4', body(33), base).changed, true);
	equal(fs.readfile(file), body(22));
	equal(config.read_masked(ctx, 'dhcp4').revision, null);
});

test('the backup of the current file survives a backwards clock step', () => {
	for (let i = 0; i < ctx.backup_keep; i++) {
		now++;
		config.save(ctx, 'dhcp4', body(i));
	}

	now -= 3600;

	let saved = config.save(ctx, 'dhcp4', body(99));

	ok(saved.backup in backups());
	equal(length(backups()), ctx.backup_keep);
	equal(config.restore(ctx, 'dhcp4', saved.backup).result, true);
	equal(fs.readfile(file), body(ctx.backup_keep - 1));
});

test('an edit during validation is detected before replacement', () => {
	let base = config.save(ctx, 'dhcp4', body(11)).revision;
	let changed = { ...ctx, validator: () => {
		fs.writefile(file, body(22));
		return { valid: true, output: '' };
	} };

	equal(config.save(changed, 'dhcp4', body(33), base).changed, true);
	equal(fs.readfile(file), body(22));
});

/* ---- what the audits and the texts made at random found, before no comment was shown ---- */

// Whole files, most of them with something wrong
const FILES = [
	'{ "\\u0070assword": Plain1 }',
	'{} // "\\u0070assword": Plain1\n',
	'{} // "\\u0070assword": "Plain1"\n',
	'{ "password": // below\n "Plain1" }',
	'{ "password": // below\n Plain1 }',
	'{ "password": /* two\n lines */ Plain1 }',
	'{ "x": 1, "password": #Plain1\n}',
	'{ "basic-auth-password": // see "HA" tab\n "Real99" }',
	'{ "secret" /* "a" */ : /* it"s */ "Real99", "x": 1 }',
	'{ "PASSWORD": "Real99", "Key-SECRET": "Real98" }',
	'{ "password": /* of */ { "x": "Real98" } }',
	'{ "password": // "hint"\n Bare99\n }',
	'{ "password": /* "hint" */\n Bare99, "x": 1 }',
	'{ "password": # it"s below\n // "here"\n Bare99 }',
	'{ "password" // "a"\n : Bare99 }',
	'{ "PASSWORD": // below\n Bare99 }',
	'{ "x": 1 /* "password": Bare99 */ }',
	'{ "x": 1 /* "password": #Bare99 */\n }',
	'{ "password: "Bare99" }',
	'{ PASSWORD: Bare99 }',
	'{ password": "Bare99" }',
	'{ password: Bare99 }',
	'{ "password": "Bare99 }',
	'{ "password": Bare99" }',
	'{ "password" "Bare99" }',
	'{ "password"= "Bare99" }',
	'{ "password"": "Bare99" }',
	'{ "a": "b, "password": "Bare99" }',
	'{ "a": b", "password": "Bare99" }',
	'{ "secret": "a\n, "password": Bare99 }',
	'{ "key-secret": \'Bare99\' }',
	'{ /* "password": "Bare99" }',
	'{ "x": 1 "password": // "a"\n "Bare99" ',
	'{ "password" // a\n "" // b\n "Bare99" }',
	'{ "password= // a\n : "Bare99" }',
	'{ "password" // a\n " // b\n "Bare99" }',
	'{ "password": "Bare99/* a */ }',
	'{ "a: 1, // "password" // "b"\n// : "Bare99"\n}',
	'{ password #\n:\n"Bare99", "a": 1 }',
	'{ "password": "a"Bare99" }',
	'{ "password": ""Bare99" }',
	'{ "password": "a, Bare99\n }',
	'{ "a": [\n// "password": // Real99\n"br-lan" ] }',
	'{ "a": [\n// "password": #Real99\n"br-lan" ] }',
	'{ "a": [\n# "secret":\t/* Real99\n/* ok */ "br-lan" ] }',
	'{ /* "password": Real99 */ "a": 1 }',
	'{ /* "password": Real99*/ "a": 1 }',
	'{ /*\n "password": "Real99\n "user": 1 */ "a": 1 }',
	'{ /* "password": Real99, "user": "x" */ "a": 1 }',
	'{ // "password": "a\\"Real99"\n"a": 1 }',
	'{ // "password": "a"Real99"\n"a": 1 }',
	'{ "password": /* "password": Real98 */ "Real99" }',
	'{ /* "password": "Real99 */ "a": 1 }',
	'{ // "password": "a\\", Real99"\n"a": 1 }',
	'{ "a": /* "password": "Real99 */ "" }',
	'{\n# "password":\n#"Real99"\n"b": 2 }',
	'{\n// "password":\n//   "Real99",\n// "a": 1\n"b": 2 }',
	'{\n# "password":\n\t# Real99\n"b": 2 }',
	'{ "a": 1,\n#\n"password": "Real99" }',
	'{ "a": 1, "password":\n#\n"Real99" }',
	'{ "a": 1, "password"\n#\n://\n"Real99" }',
	'{ /* "password": */ // Real99\n"a": "b" }',
	'{ /** the db **/ "password": "Real99", /* x */ "a": 1 }',
	'{ /** "password": "Real99" **/ "a": 1, /* x */ "b": 2 }',
	'{ "a": 1, "password": "Real99" /***/ }',
	'{ "\\u0070assword: "Real99" }',
	'{ "p\\u0061ssw\\u006Frd": "Real99 }',
	'{ "key-\\u0053e\\u0063ret" "Real99" }',
	'{ "a": x, // "password": // Real99\n"b": "c" }',
	'{ "a": x, /* "password": Real99 */ "b": "c" }',
	'{ "a": x, "password": /* "secret": Real99 */ "Real99" }',
	'{ "a": x, "password"/* "secret": #Real99\n */: true }',
	'{ "a": x, /* "secret": "b"\t*/"password": # it"s\nReal99 }',
	'{ "a": x, "password": "a\\", Real99" }',
	'{ password": "a\\", Real99" }',
	'{ "url": http://x/, "password":\n "Real99" }',
	'{ "a": "x", "password": "Real99\n, "b": "c" }',
	'{ "password": "a\\"b" Real99 }'
];

const M = config.MASK;

// What stands in a file between two brackets
const PIECES = [
	'/* "password": // old db\n "Real99" */',
	'/* "password" # old db\n : "Real99" */',
	'/* "password": // one\n // two\n\n "Real99", "user": "bob" */',
	'// "password": // note\n// "Real99"',
	'# "password" // note\n# : "Real99"',
	'// "password": /* a, b */ "Real99"',
	'# "password" /* a,\n# b */ : "Real99"',
	'/**\n * "password": // old\n * "Real99"\n */',
	'//// "password":\n//// "Real99"',
	'/* "password" = "Real99" // was "Real99" */',
	'/* "password": Real99 *//* "b": "keep" */',
	'/* "password": // */ /* "Real99" */',
	'// "password":\n/* "Real99" */',
	'/* "password": */ /* Real99 */',
	'/* "password": // Real99\n "user": "bob" */',
	'// "password": // Real98, Real99\n// // Real97\n// "user": "bob"',
	'/* "password": // was "Real98"\n "Real99" */',
	'// "password": "Real99", // was "Real98"',
	'// "password": "Real99",\n//  "Real98",\n// "user": "bob"',
	'// "password": null // "Real99"',
	'"password": // "Real98",\n "Real99",',
	'"password" /* "Real98" */ : "Real99" /* "Real97" */,',
	'"password": "Real99", // was "Real98"',
	'"password": "Real99",\n// "Real98",\n',
	"// 'password': 'Real99'",
	'# the password: Real99',
	'// "\\"password\\": \\"Real99\\""',
	'/*\n*"password": // a\n*"Real99"\n*/',
	'/*\n ** "password":\n **\n ** "Real99"\n **/',
	'/*\n * "password"\n *\n *: "Real99"\n */',
	'/*\n * "password":\n *Real99\n */',
	'// "password": "Real99",\r\n// "Real98"\r\n',
	'"password": "Real99",\r\n// "Real98"\r\n',
	'// "password": // a\r\n// "Real99"\r\n',
	'/* "password":\n// "secret": Real98\n "Real99" */',
	'/* "password": // "secret": // a\n// "Real98"\n "Real99" */',
	'/* "secret" */ // note\n/* : "Real99" */',
	'# "secret"\n#\n/*** note */\n// : // "Real98"\n# "Real99"',
	'/* "secret" */ /* a */ /* : */ // b\n// Real99',
	'// // "secret" /* a */\n// /* b */ : "Real99"\n// "user": "bob"',
	'"password": "Real99", // "user": "bob"',
	'"password": "Real99",\n// see "HA" tab\n',
	'"password": "Real99", // "nets": [\n// "br-lan" ]\n',
	'/* "password" \'Real99\' */',
	`/* "password" ${M}Real99 */`,
	'/* "password"\n// old\n// : "Real99"\n*/',
	'/* "password" * //: "Real99" */',
	'// password: //\n//* Real99\n',
	'/* "password": /* "x\n"user": "Real99" */',
	'// "password": /* x\n// "user": 1 */ Real99\n',
	'/* "password"\n"secret": [ "Real99" ] */',
	'/* "password":\n"password":"Real99"} password{ */',
	'/* "password":\n"secret": "Real99" */',
	'// "password": "the old": // Real99\n',
	'/* "password": "password" /*\n= \'Real99\' */',
	'// password: /* old */ "Real99"\n',
	'// the password was "Real99" then\n',
	'/* "password": Real99//x] */',
	'/* "password": Real99 *********/',
	'x" "secret": Plain1\n',
	'"password": secret": "Real99"',
	'"password": x "secret": Real99',
	'"password": "Real98, "secret": # c\n"Real99"',
	'"password // see "HA" tab\n"Real99"',
	'"password \n"Real99"',
	'"password" // a\n, "Real99"',
	'"password" // a\n,""Real99"',
	'"password": /* "x": 1 */ "Real99=,url79"\n:1',
	'"password":"Real99, name4": /* "x" */\nnull',
	'"password": "new", // was "Real99": rotated 2026',
	'"password": "new", // "old": "Real99"',
	'"password": "new",\n// "Real99": old\n',
	'"basic-auth-password": /* was "Real99": x */ "new",',
	'// "basic-auth-password":\n// "Real99": note\n',
	'// the password is Real99 now\n',
	'/* ftp://user:Real99@host/ */',
	'"url": "http:\\/\\/admin:Real99@10.0.0.1:8001\\/",',
	'"url": "http://admin\\u003aReal99@10.0.0.1:8001/",',
	'"a": \'x\', "password": \'Real99\',',
	'"a": 1,, "password": "Real99",',
	'"password": NaN Real99,'
];

const SECRET = /(Real|Bare|Plain)[0-9]+/;

test('a reader sees no secret of a file, in order or not, in a comment or not', () => {
	for (let content in [ ...FILES, ...map(PIECES, piece => `{ ${piece}\n"interfaces": [ "br-lan" ] }`),
		...map(PIECES, piece => `{ "a": x, ${piece}\n"interfaces": [ "br-lan" ] }`) ]) {
		let found = config.mask_secrets(content);

		equal(match(found.content, SECRET), null, content);
		equal(config.mask_secrets(found.content).content, found.content, 'once');

		if (found.withheld) {
			equal(found.content, '');
			continue;
		}

		// What Kea reads is the same but for the secrets, on the same lines.
		if (!match(content, /,,/))
			equal([ jsonc.parse(content).error, jsonc.parse(found.content).error ], [ null, null ], content);

		equal(length(split(found.content, '\n')), length(split(content, '\n')), content);
		equal(keys(jsonc.parse(found.content).config), keys(jsonc.parse(content).config), content);
		ok(config.save(ctx, 'dhcp_ddns', found.content).result === false, 'nor is it written back');
	}
});

test('a reader learns only where the error is in a file with a secret that is not in order', () => {
	let ddns = config.path(ctx, 'dhcp_ddns');
	let said = '';
	let echo = config.context({ ...ctx, validator: (name, file) => ({ valid: false, output: name == 'dhcp_ddns' ? said : '' }) });

	for (let content in FILES) {
		fs.writefile(ddns, content);
		said = `${ddns}:3.5-12: syntax error, unexpected ${jsonc.strip_comments(content)}`;

		let reply = config.read_masked(echo, 'dhcp_ddns');

		equal(match(sprintf('%J', reply), SECRET), null, content);
		equal(match(sprintf('%J', config.validate_all(echo)), SECRET), null, content);

		if (reply.withheld)
			equal([ reply.content, reply.validation ], [ '', 'error at 3.5-12 [hidden]' ]);
	}

	// Another file that is not in order says nothing of one that does not include it.
	let other = ctx.conf_dir + '/peers.json';

	fs.writefile(ddns, '{ "a": 1 }');
	fs.writefile(other, '"password": Real99');
	said = `${ddns}:1.3: "a" is not known`;
	equal(config.read_masked(echo, 'dhcp_ddns').validation, said);
	fs.writefile(ddns, `{ "a": 1, <?include "${other}"?> }`);
	equal(config.read_masked(echo, 'dhcp_ddns').validation, 'error at 1.3 [hidden]');
	fs.unlink(other);
	fs.unlink(ddns);
});

test('a NUL byte or its escape hides nothing from the search for secrets', () => {
	let ddns = config.path(ctx, 'dhcp_ddns');

	for (let nul in [ '\\u0000', '\\\\u0000', '\0' ])
		for (let content in [
			`{ "a": "x${nul}", "password": "Real99" } // Real99 of before\n`,
			`{ // x${nul}\n"password": "Real99" }`,
			`{ "url": "${nul}http://admin:Real99@10.0.0.1/" }`
		]) {
			let found = config.mask_secrets(content);

			equal(match(found.content, SECRET), null, content);
			equal(found.withheld || found.masked > 0, true, content);

			fs.writefile(ddns, content);
			ok(index(config.mask_known(ctx, 'bad string Real99 here'), 'Real99') < 0, content);
		}

	fs.unlink(ddns);
	equal(config.mask_secrets('{ "url": "http://u:pp@Real99@h/x", "b": "http://192.168.1.1:8067/boot?mail=x@y", "c": "x@y" }').content,
		`{ "url": "http://u:${M}@h/x", "b": "http://192.168.1.1:8067/boot?mail=x@y", "c": "x@y" }`);
});

test('what Kea takes beyond JSON is no error, and its text is shown', () => {
	let secret = '"password": "Real99"';

	for (let content in [
		`{ "a": .5, "b": -.5, "c": [ .1, 1.5 ], ${secret} }`,
		`{ ${secret},, "b": 2,, }`,
		`{ "l": [ 1,, 2,, ], ${secret}, }`,
		`{ ${secret}, <?include "/etc/kea/subnets.json"?> }`,
		`{ <?include "/etc/kea/a.json"?>, ${secret} }`,
		`{ "a": 1, <? include\n"/etc/kea/a#b//c.json" ?>, ${secret} }`,
		`{ "l": [ <?include "/etc/kea/a.json"?> ], "keys": <?include "/etc/kea/b.json"?>, ${secret} }`,
		`${secret}, "b": 1`,
		`{ ${secret} }, { ${secret} }`
	]) {
		let found = config.mask_secrets(content);

		equal([ found.withheld, found.masked > 0, match(found.content, SECRET) ], [ false, true, null ], content);
	}

	// Kea ends the name of the file at the first quote.
	for (let content in [
		`{ <?include "/etc/kea/a\\"?>, ${secret} }`,
		`{ <?include '/etc/kea/a.json'?>, ${secret} }`,
		`{ <?include "/etc/kea/a.json", ${secret} }`,
		`{ "a": 1 ? 2, ${secret} }`,
		`{ "a" "b", ${secret} }`
	])
		equal(config.mask_secrets(content), { content: '', masked: 0, withheld: true }, content);
});

test('a reader gets what Kea says of a file only when that has no secret', () => {
	let ddns = config.path(ctx, 'dhcp_ddns');
	let valid = false;
	let echo = config.context({ ...ctx, validator: (name, file) => ({ valid, output: `${file}:3.5: Real99 is said here` }) });
	let bin = config.binary(ctx, 'dhcp_ddns');
	let there = fs.access(bin);
	let told = content => {
		fs.writefile(ddns, content);

		let said = config.read_masked(echo, 'dhcp_ddns').validation;

		equal(config.validate_all(echo).dhcp_ddns.output, said, content);

		return said;
	};

	equal(config.validate_all(echo).ctrl_agent.output, 'binary or config file is missing');

	if (!there) {
		fs.writefile(bin, '');
		fs.chmod(bin, 0o755);
	}

	let key_file = ctx.conf_dir + '/tsig.key', inner = ctx.conf_dir + '/inner.json', outer = root + '/outer.json';

	fs.writefile(inner, '{ "secret": "Real99" }');
	fs.writefile(outer, '{ "u": "http://admin:Real99@192.0.2.1/" }');

	// Kea quotes a value as written, as read, or a part of it that nobody can foretell.
	for (let content in [ '{ "secret": "Real99" }', '{ "secret": \'Real99\' }', '{ "a": { "db-password": "O\'Real99 x" } }', '{ "secret": [ 1 ] }',
		'{ "u": "http:\\/\\/admin:Real99\\u20ac@192.0.2.1\\/" }', '{ "u": "http://admin:Real,99@192.0.2.1/x" }',
		'{ "u": "http://[::1]:Real99@192.0.2.1/" }', '{ "u": "http://[admin:Real99]@192.0.2.1/" }', '{ "u": "http://admin:+12/Real99@192.0.2.1/" }',
		`{ "secret-file": "${key_file}" }`, `{ "a": <?include "${inner}"?> }`, `{ "a": <?include "${outer}"?> }`, '{ "a": Real99, "b": "secret" }' ])
		equal([ content, told(content) ], [ content, 'error at 3.5 [hidden]' ]);

	// A quote is missing, or a tab stands in a string: the URL goes on in the next line, or began before it.
	for (let gap in [ '\n', '\r\n', '\n\n\t' ])
		for (let url in [ `https://admin:Real99${gap}tail@192.0.2.1/`, `https://admin:${gap}Real99@192.0.2.1/`, `https://${gap}admin:Real99@192.0.2.1/` ]) {
			equal([ url, told(`{ "u": "${url}" }`) ], [ url, 'error at 3.5 [hidden]' ]);
			equal([ url, config.read_masked(echo, 'dhcp_ddns').withheld ], [ url, true ]);
			equal(index(config.mask_secrets(`{ "a": 1 /* ${url} */ }`).content, 'Real99'), -1, url);
		}

	// Without one it is told, also when a file is not in order, or only a comment or a path has the word.
	for (let content in [ '{ "a": 1 }', '{ "a": Real99 }', '{ "a": 1 } // the password is elsewhere', '{ "password-file": "/etc/kea/pw" }', '{ "password": null }',
		'{ "u": "http://192.0.2.1:8000/", "m": "a@example.org" }' ])
		equal([ content, told(content) ], [ content, `${ddns}:3.5: Real99 is said here` ]);

	// The daemon for DNS writes a colon between the line and the column, and a hook no place at all.
	fs.writefile(key_file, '{}');
	fs.writefile(ddns, `{ "secret": "Real99", "a": <?include "${inner}"?>, "b": <?include "${outer}"?>, "c": <?include "${key_file}"?> }`);

	for (let row in [ [ `bits left over Real99 (${ddns}:12:32)`, 'error at 12:32 [hidden]' ], [ 'bad url Real99', 'the file has an error [hidden]' ],
		// Inside of a string Kea tells how far it got, and an error may be in another file.
		[ `x\n${ddns}:5.11-37 (near 23): Bad escape in "Real99\\q"`, 'error at 5.11-37 [hidden]' ],
		[ `${outer}:12.24-31: syntax error, unexpected Real99`, 'error in an included file at 12.24-31 [hidden]' ],
		// Kea may name the place of an entry of before behind that of the error.
		[ `${inner}:3:1: duplicate secret entries in map (previous at ${ddns}:3:19)`, 'error in an included file at 3:1 [hidden]' ],
		[ `${key_file}:3:1: duplicate secret entries in map (previous at ${ddns}:3:19)`, 'error in an included file at 3:1 [hidden]' ],
		[ `${ddns}:3:19: duplicate secret entries in map (previous at ${inner}:3:1)`, 'error at 3:19 [hidden]' ],
		// A comma too many is no error, and comes before it.
		[ `2026-12-29 14:13:29.022 WARN  [kea-dhcp4.dhcp4/1.2] DHCP4_CONFIG_SYNTAX_WARNING configuration syntax warning: ${ddns}:2.45: Extraneous comma.\n` +
			`Syntax check failed with: ${ddns}:5.2-8: got unexpected keyword "Real99"`, 'error at 5.2-8 [hidden]' ] ])
		equal(config.read_masked(config.context({ ...ctx, validator: () => ({ valid: false, output: row[0] }) }), 'dhcp_ddns').validation, row[1]);

	// A file that somebody replaced while Kea looked at it
	fs.writefile(ddns, '{ "a": 1 }');

	let races = config.context({ ...ctx, validator: (name, file) => {
		fs.writefile(file, '{ "secret": "Real99" }');

		return { valid: false, output: `${file}:3.5: Real99` };
	} });

	equal(config.read_masked(races, 'dhcp_ddns').validation, 'error at 3.5 [hidden]');

	// The same for one that it includes, and only Kea has read the secret
	let spoils = config.context({ ...ctx, validator: (name, file) => {
		fs.writefile(inner, '{ "secret": "Real99" }');

		return { valid: false, output: `${inner}:3.5: Real99` };
	} });

	fs.writefile(inner, '{ "a": 1 }');
	fs.writefile(ddns, `{ "a": <?include "${inner}"?> }`);
	equal(config.read_masked(spoils, 'dhcp_ddns').validation, 'error in an included file at 3.5 [hidden]');

	// Or it had the secret before that, and is another one or gone then
	for (let after in [ '{ "a": 1 }', null ]) {
		let repairs = config.context({ ...ctx, validator: (name, file) => {
			let output = `${inner}:3.5: ${fs.readfile(inner)}`;

			if (name != 'dhcp_ddns')
				return { valid: true, output: '' };

			after != null ? fs.writefile(inner, after) : fs.unlink(inner);

			return { valid: false, output };
		} });

		for (let method in [ () => config.read_masked(repairs, 'dhcp_ddns').validation, () => config.validate_all(repairs).dhcp_ddns.output ]) {
			fs.writefile(inner, '{ "secret": "Real99" }');
			fs.writefile(ddns, `{ "a": <?include "${inner}"?> }`);
			equal(method(), 'error in an included file at 3.5 [hidden]');
		}
	}

	// What the application says itself has nothing of the file in it.
	let bare = config.context({ ...ctx, sbin_dir: root + '/none', validator: null });

	fs.writefile(ddns, '{ "secret": "Real99" }');
	equal([ config.read_masked(bare, 'dhcp_ddns').validation, config.read_masked(bare, 'dhcp_ddns').check ],
		[ `binary is not installed: ${root}/none/kea-dhcp-ddns`, null ]);

	// Of a file that Kea takes there is nothing to tell but that.
	valid = true;
	equal([ told('{ "secret": "Real99" }'), told('{ "a": 1 }') ], [ '', `${ddns}:3.5: Real99 is said here` ]);

	if (!there)
		fs.unlink(bin);

	fs.unlink(inner);
	fs.unlink(outer);
	fs.unlink(ddns);
});

test('in what Kea says its secrets are masked for a user who may change the file, too', () => {
	let content = '{ "Dhcp4": { "a-password": "LongSecret99", "b-password": "*", "key-secret": 12345678, "url": "http://admin:UrlPass99@10.0.0.1:8001/" } }';

	equal(config.mask_known(ctx, 'invalid port UrlPass99@10.0.0.1 in http://admin:UrlPass99@10.0.0.1:8001/', content),
		`invalid port ${M}@10.0.0.1 in http://admin:${M}@10.0.0.1:8001/`);
	equal(config.mask_known(ctx, 'error in LongSecret99 here', content), `error in ${M} here`);
	equal(config.mask_known(ctx, 'got 12345678', content), `got ${M}`);
	equal(config.mask_known(ctx, 'no file of UrlPass77 there', '{ "Dhcp4": { <?include "http://u:UrlPass77@h/a.json"?> } }'), `no file of ${M} there`);
	equal(config.mask_known(ctx, 'http://10.0.0.1:8001/ null', '{ "password": null, "a": "http://10.0.0.1:8001/" }'), 'http://10.0.0.1:8001/ null');

	// In a text that is not in order this is what stands behind the name.
	for (let broken in [ '{ "a": { "secret": "Open99 } }\n', '{ "a": "x, "basic-auth-password" : "Open99", }', '{ "secret": \'Open99\' }' ])
		equal(config.mask_known(ctx, 'bad string Open99 here', broken), `bad string ${M} here`, broken);

	equal(config.mask_known(ctx, 'bad string Open99 here', '{ "a": "\0", "secret": "Open99 } }'), `bad string ${M} here`);

	// Whoever gets this may read the file. A word without quotes may be in any line.
	equal(config.mask_known(ctx, 'listening on interface br-lan', '{ "a": "x } // your password in a file, secret: on'), 'listening on interface br-lan');

	// A word in a comment is not looked for.
	equal(config.mask_known(ctx, 'HA is on, see the wiki', '{ "password": // see "HA"\n "Real99" } // password: see the wiki'),
		'HA is on, see the wiki');
});

// All that looks for something in a text has to go by the same tokens. Kea takes an
// include directive everywhere, and what is in the file may be nothing.
test('an include directive hides no secret, wherever it stands', () => {
	let d = `<?include "${ctx.conf_dir}/none.json"?>`;

	for (let content in [
		`{ "password" ${d} : "Real99" }`,
		`{ "password" ${d} /* x */ ${d}\n: "Real99" }`,
		`{ "password": ${d} "Real99", "b": 1 }`,
		`{ "basic-auth-password" ${d} : ${d} "Real99" }`,
		`{ "secret" ${d} : { "k": "Real99" } }`,
		`{ "secret": ${d} [ "Real99", ${d} { "k": "Real99" } ] }`,
		`{ "secret" ${d} : Real99 }`,
		`{ "l": [ { "password": ${d} "Real99" } ], "m": ${d}, "n": ${d} }`,
		// The name of the value may be in the file.
		`{ "password-file" ${d} : "Real99", "a": ${d} "Real99" }`
	]) {
		let found = config.mask_secrets(content);

		equal(match(found.content, SECRET), null, content);

		// A bare word is no JSON.
		if (index(content, ': Real99') < 0)
			equal([ found.withheld, found.masked > 0 ], [ false, true ], content);

		if (!found.withheld)
			ok(config.forbidden(ctx, 'dhcp4', found.content) != null, content);

		equal(config.mask_known(ctx, 'bad string Real99 here', content), `bad string ${M} here`, content);
	}

	// A value from the other file is none of this one.
	let plain = `{ "password": ${d}, "b": ${d} }`;

	equal(config.mask_secrets(plain), { content: plain, masked: 0, withheld: false });
	equal(config.mask_secrets(`{ <?include "/etc/kea/a\\b.json"?>, "password": "Real99" }`).content,
		`{ <?include "/etc/kea/a\\b.json"?>, "password": "${M}" }`, 'a backslash is one to Kea');
	equal(config.mask_secrets(`{ "a": "x\ny", "password": "Real99" }`).withheld, true, 'a string does not go on over the end of the line');
});

// Kea puts the files together sign by sign: a list may end in one and begin in another.
test('a reader does not see a text that includes a piece of a file', () => {
	let file = config.path(ctx, 'dhcp4');
	let before = fs.readfile(file);
	let other = ctx.conf_dir + '/piece.json', deeper = root + '/deeper.txt';
	let seen_with = (piece, text) => {
		fs.writefile(other, piece);
		fs.writefile(file, sprintf(text, `<?include "${other}"?>`));

		return config.read_masked(ctx, 'dhcp4');
	};
	let list = '{ "Dhcp4": { "user-context": { "a": [ %s "Real99" ] } } }';

	for (let piece in [ '], "password": [', '1 ], "password": [ 2,', '"b', '\\', `<?include "${deeper}"?>` ]) {
		fs.writefile(deeper, '], "password": [');

		let found = seen_with(piece, list);

		equal([ piece, found.content, found.withheld, found.masked ], [ piece, '', true, 0 ]);
	}

	// Whole ones, and none
	fs.writefile(deeper, '# nothing\n');

	for (let piece in [ '', '1,', '1, 2,', '"b",', '{ "b": 1 },', `<?include "${deeper}"?>`, '<?include "/none"?>' ])
		equal([ piece, index(seen_with(piece, list).content, 'Real99') > 0 ], [ piece, true ]);

	for (let piece in [ '"b": 1,', '"b": 1, "c": [ 2 ],', '' ])
		equal([ piece, seen_with(piece, '{ "Dhcp4": { %s "a": 1 } }').withheld ], [ piece, false ]);

	equal(seen_with('"b": 1,', '{ "Dhcp4": { %s "a": 1, "password": "Real99" } }').content,
		`{ "Dhcp4": { <?include "${other}"?> "a": 1, "password": "${M}" } }`);

	// Kea goes ten files deep, and refuses one that includes itself.
	equal(seen_with(`<?include "${other}"?>`, list).withheld, true);

	// The name of the value stands in the file, or the colon, or a part of the value.
	let context = '{ "Dhcp4": { "user-context": { "a": 1 %s } } }';

	for (let row in [
		[ '"password"', ', %s : "Real99"', `: "${M}"` ],
		[ '"password": // of Real98\n', ', %s "Real99"', `"${M}"` ],
		[ ', "password"', '%s: "Real99"', `: "${M}"` ],
		[ ', "\\u0070assword": <?include "/none"?>', '%s "Real99"', `"${M}"` ],
		[ ':', ', "password" %s "Real99"', `"${M}"` ],
		[ '/* nothing */', ', "password" %s : "Real99"', `: "${M}"` ],
		[ '"b": 2, "password"', ', %s : { "x": [ "Real99" ] }', `: "${M}"` ],
		[ '"x": 1,', ', "password": { %s "y": "Real99" }', `, "password": "${M}"` ],
		[ '{', ', "password": %s "y": "Real99" }', null ],
		[ '"Real99" }', ', "password": { "y": %s', null ],
		[ '], "password": [', ', "b": [ 1 %s "Real99" ]', null ]
	]) {
		let found = seen_with(row[0], sprintf(context, row[1]));

		equal([ row, match(found.content, /Real9/), found.withheld ], [ row, null, row[2] == null ]);
		ok(row[2] == null || index(found.content, row[2]) > 0, found.content);
	}

	// With two files that are each whole by itself
	fs.writefile(deeper, ', "b"');
	equal(match(seen_with('"password": <?include "/none"?>', `{ "Dhcp4": { "user-context": { %s "Real99" <?include "${deeper}"?>: 5 } } }`).content, /Real99/), null);

	// A value in a file is in none of the text, and a file without anything in it says
	// nothing of a name.
	equal(seen_with('"Real99"', '{ "Dhcp4": { "user-context": { "password": %s, "b": 1 } } } // x').content,
		`{ "Dhcp4": { "user-context": { "password": <?include "${other}"?>, "b": 1 } } } // ${config.HIDDEN}`);
	equal(seen_with('# nothing', `{ "Dhcp4": %s { "valid-lifetime": <?include "${other}"?> 100, "user-context": { "password": "Real99" } } }`).content,
		`{ "Dhcp4": <?include "${other}"?> { "valid-lifetime": <?include "${other}"?> 100, "user-context": { "password": "${M}" } } }`);

	// What Kea takes for a directive and is not known here
	for (let directive in [ `<?include "${ctx.conf_dir}/x\\"?>`, `<?${sprintf('%5000s', '')}include "${other}"?>` ]) {
		fs.writefile(file, `{ "Dhcp4": { "user-context": { ${directive} "Real99" } } }`);
		equal(config.read_masked(ctx, 'dhcp4').withheld, true);
	}

	// Large ones are looked at as a whole.
	let many = join(',\n', map([ ...split(sprintf('%400s', ''), '') ], () => '{ "ip-address": "192.0.2.1" }'));

	for (let row in [ [ many, 'a": [ %s ], "' ], [ many + ',', 'a": [ %s 1 ], "' ], [ `[ ${many} ]`, 'a": %s, "' ],
	                  [ `"b": [ ${many} ]`, 'a": 1, %s, "' ], [ `"b": [ ${many} ],\n`, 'a": 1, %s "' ],
	                  [ many + ', // the last', 'a": [ %s 1 ], "' ], [ many + ',\n# the last\n', 'a": [ %s 1 ], "' ] ]) {
		let found = seen_with(row[0], `{ "Dhcp4": { "${row[1]}password": "Real99" } }`);

		equal([ row[1], found.withheld, found.masked ], [ row[1], false, 1 ]);
		equal(match(found.content, /Real99/), null);
	}

	for (let row in [ [ many + ' ], "x": [', 'a": [ %s ], "' ], [ '"' + many, 'a": [ %s ], "' ], [ many + ' "x"', 'a": [ %s ], "' ] ])
		equal(match(seen_with(row[0], `{ "Dhcp4": { "${row[1]}password": "Real99" } }`).content, /Real99/), null, row[1]);

	fs.unlink(other);
	fs.unlink(deeper);

	if (before != null)
		fs.writefile(file, before);
	else
		fs.unlink(file);
});

test('whatever a name has in it, with a password or a secret in it its value is one', () => {
	for (let name in [ 'password', 'Password', 'my-secret', 'db_password', 'dbpassword', 'passwords', 'password1', 'old password',
		'\\u0000password', 'my\\u0000-password', 'api\\u0000_secret', 'password\\u0000', '\\u0070assword', 'secret\\u0000-file\\u0000',
		'\\tsecret', 'x\\"password', 'password-files', 'x-file\\npassword', 'password-file\\n', 'x\\u000apassword' ]) {
		let content = `{ "a": 1, "${name}": "Real99" } // Real99 of before\n`;
		let found = config.mask_secrets(content);

		equal([ match(found.content, SECRET), found.withheld, found.masked ], [ null, false, 2 ], content);
		equal(config.mask_secrets(found.content).content, found.content, content);
		ok(config.forbidden(ctx, 'dhcp4', found.content) != null, content);
	}

	for (let name in [ 'password-file', 'secret-file', 'basic-auth-password-file', 'passwd', 'comment' ])
		equal(config.mask_secrets(`{ "${name}": "/etc/kea/pw", "b": 1 }`).content, `{ "${name}": "/etc/kea/pw", "b": 1 }`, name);
});

test('a password in a URL is found whatever it is made of', () => {
	let shown = value => jsonc.parse(config.mask_secrets(sprintf('{ "u": %J } // Real99', value)).content).config?.u;

	for (let row in [
		[ 'http://user:Real99@h/', `http://user:${M}@h/` ],
		[ 'http://user:Real"99@h/', `http://user:${M}@h/` ],
		[ 'http://user:Real 99\t@h/', `http://user:${M}@h/` ],
		[ 'http://user:Real\n99@h/', `http://user:${M}@h/` ],
		[ 'http://user:Real\u000099@h/', `http://user:${M}@h/` ],
		[ 'x\nhttp://us\ner:Real\n99@h/\ny', `x\nhttp://us\ner:${M}@h/\ny` ],
		[ 'http://us\u0000er:Real99@h/', `http://us\u0000er:${M}@h/` ],
		[ 'http://us er"x:Real99@h/', `http://us er"x:${M}@h/` ],
		[ 'http://a@b.org:Real99@h/', `http://a@b.org:${M}@h/` ],
		[ 'http://user:Re@al:99@h/', `http://user:${M}@h/` ],
		[ 'http://user:aB3/Real99==@h:8000/', `http://user:${M}@h:8000/` ],
		[ 'http://user:99/a@h/', 'http://user:99/a@h/' ],
		// Of two only one is left: a password may have anything in it, also a URL.
		[ 'http://a:Real99@h/ and http://b:Real98@i/', `http://a:${M}@i/` ],
		[ 'http://a:80/ and http://b:Real98@i/', `http://a:80/ and http://b:${M}@i/` ],
		[ 'http://user:one@Real two/three@h/', `http://user:${M}@h/` ],
		[ 'http://user:one/two@Real three@h/', `http://user:${M}@h/` ],
		[ 'postgresql://kea:Real99@[2001:db8::1]:5432/kea', `postgresql://kea:${M}@[2001:db8::1]:5432/kea` ],
		[ '://:Real99@h', `://:${M}@h` ],
		[ 'http://user:/Real99@h/', `http://user:${M}@h/` ],
		[ 'http://user:9a/Real99@h/', `http://user:${M}@h/` ],
		[ 'http://user:9@h/', `http://user:${M}@h/` ],
		[ 'http://user:Real://b:99@h/', `http://user:${M}@h/` ],
		[ 'http://user:Re al@Real99@h/', `http://user:${M}@h/` ],
		[ 'http://user:Re\u0000al/99@h/', `http://user:${M}@h/` ],
		[ 'http://[user:Real99@h/', `http://[user:${M}@h/` ],
		[ 'http://[user]:Real99@h/', `http://[user]:${M}@h/` ],
		[ 'http://DOMAIN\\user:Real99@h/', `http://DOMAIN\\user:${M}@h/` ],
		[ 'http://user://Real99@h/', `http://user:${M}@h/` ],
		[ 'http://[2001:db8::1]:8000/x@y', 'http://[2001:db8::1]:8000/x@y' ],
		[ 'http://[fe80::1%eth0]:8000/x@y', 'http://[fe80::1%eth0]:8000/x@y' ],
		[ 'see http://user:Real@99/x@h/', `see http://user:${M}@h/` ],
		[ 'see http://user:Real@99/x@h/ or http://user:1a/Real99@h/', `see http://user:${M}@h/` ],
		[ 'see\thttp://user:aB3/Real99@h/x\tuser@example.org', `see\thttp://user:${M}@example.org` ],
		[ 'http://h/a:b@c', 'http://h/a:b@c' ],
		[ 'http://h/ b:c@d', 'http://h/ b:c@d' ]
	])
		equal(shown(row[0]), row[1], row[0]);

	// Nothing of that: the comments stay as well.
	for (let value in [ 'http://10.0.0.1:8000/', 'http://10.0.0.1:8000/boot?mail=a@b.org', 'http://[2001:db8::1]:8000/a@b', 'http://h/a:b@c',
		'http://user@h/', 'http://h:80/ (ask admin@example.org)', 'a:b@c', 'see http://h' ]) {
		let content = sprintf('{ "u": %J, "mail": "admin@example.org" } // by me@example.org\n', value);

		equal(config.mask_secrets(content), { content, masked: 0, withheld: false }, value);
	}

	for (let escape in [ '\\n', '\\u000a', '\\u000A', '\\r', '\\u0000', '\\t', '\\u0020', '\\"', '\\u0022', '\\\\', '\\u005c', '\\/x', '\\u002fx', '\\u0040' ]) {
		let content = `{ "u": "http:\\/\\/user:Real${escape}99\\u0040h/" }`;
		let found = config.mask_secrets(content);

		equal([ found.withheld, found.masked, jsonc.parse(found.content).config?.u ], [ false, 1, `http://user:${M}@h/` ], content);
	}

	// A zone does not make a host of what stands before the last "@", and nothing is no password.
	equal(config.mask_secrets('{ "u": "http://[fe80:99ab%@[::1]:8000/" }').content, `{ "u": "http://[fe80:${M}@[::1]:8000/" }`);
	equal(config.mask_secrets('{ "u": "http://user:@h/" }'), { content: '{ "u": "http://user:@h/" }', masked: 0, withheld: false });

	// In a comment, and in a text that is not in order
	for (let url in [ 'http://user:Real/99@h/', 'http:\\/\\/user:Real99@h', 'http:\\u002f/user:Real99@h', '\0 http://user:Real99@h' ])
		equal(config.mask_secrets(`{ "a": 1 } // ${url}`).content, '{ "a": 1 } // [hidden]', url);

	equal(config.mask_secrets('{ "a": \'http://user:Real"99@h/\' }').withheld, true);
	equal(config.mask_known(ctx, 'bad URL http://user:Real/99@h/ and http://us@er:Real99@h', '{}'),
		`bad URL http://user:${M}@h/ and http://us@er:${M}@h`);
	equal(config.mask_known(ctx, 'http://user:Real 99"x@h/ is bad', '{ "u": "http://user:Real 99\\"x@h/" }'), `http://user:${M}@h/ is bad`);
});

test('of a secret that Kea quotes in part nothing is left', () => {
	let of_kea = secret => sprintf('2026-01-01 00:00:00.000 ERROR [kea-dhcp-ddns.dctl/1.2] X not in base64 char set: %s (kea.conf:1:74)', secret);
	let file = config.path(ctx, 'dhcp_ddns');
	let before = fs.readfile(file);

	// As written in the file, and as Kea says it: one byte for "\u00f6", the end at a NUL byte
	for (let row in [ [ 'Real99+/ab\\nLMNOP', 'Real99+/ab\nLMNOP' ], [ 'Real99+/ab\\r\\nLMNOP', 'Real99+/ab\r\nLMNOP' ], [ 'Real99_\\u0000abc', 'Real99_' ],
	                  [ 'Real99-\\u00f6', 'Real99-\xf6' ], [ 'Real99-\\\\u00f6', 'Real99-\\u00f6' ], [ 'Real99-\\u0131', 'Real99-\\u0131' ],
	                  [ 'x\\u00F6Real99\\nabc', 'x\xf6Real99\nabc' ], [ 'Real99\\ntrue', 'Real99\ntrue' ] ]) {
		fs.writefile(file, `{ "DhcpDdns": { "tsig-keys": [ { "name": "a", "secret": "${row[0]}" } ] } }`);

		let lines = join('\n', config.error_lines(of_kea(row[1])));
		let told = config.mask_known(ctx, lines);

		equal([ row[0], match(told, /Real|\xf6/), index(told, M) > 0 ], [ row[0], null, true ], lines);
	}

	fs.writefile(file, '{ "DhcpDdns": { "a": "http://user:Real99\\u00f6\\n1@h/" } }');
	equal(config.mask_known(ctx, 'bad: http://user:Real99\xf6'), `bad: http://user:${M}`);

	if (before != null)
		fs.writefile(file, before);
	else
		fs.unlink(file);
});

test('of two secrets the longer one goes whole', () => {
	for (let content in [ '{ "a-secret": "Real", "b-secret": "Real99" }', '{ "b-secret": "Real99", "a-secret": "Real" }' ])
		equal(config.mask_known(ctx, 'got Real99 and Real', content), `got ${M} and ${M}`);
});

test('a password in a URL is found in a comment and in what Kea says, too', () => {
	let own = text => config.mask_known(ctx, text, '{}');

	equal(config.mask_secrets('{ "a": 1 } // http://us\0er:Real99@h').content, '{ "a": 1 } // [hidden]');
	equal(own('http://us\0er:Real99@h'), `http://us er:${M}@h`);
	equal(own('a\0b'), 'a b');

	for (let text in [ 'http://[2001:db8::1]:8000/a@b', 'http://h:8000/boot?mail=a@b.org' ])
		equal(own(text), text);

	// Nobody can tell where a URL ends in a comment.
	for (let text in [ 'http://user:my Real99@h/', 'http://user:"Real99"@h/', 'http://h:8000/boot?mail=a@b.org' ])
		equal(config.mask_secrets(`{ "a": 1 } // ${text}`).content, '{ "a": 1 } // [hidden]');

	for (let text in [ 'http://h:8000/', 'http://h/a@b', 'a@b: http://h/' ])
		equal(config.mask_secrets(`{ "a": 1 } // ${text}`).content, `{ "a": 1 } // ${text}`);

	for (let row in [ [ 'http://:Real99@h', `http://:${M}@h` ], [ 'http://user:123456@h', `http://user:${M}@h` ],
		[ 'http://user:9a/Real99@h', `http://user:${M}@h` ], [ 'http://user:Real:99@h', `http://user:${M}@h` ] ]) {
		equal(own(row[0]), row[1]);
		equal(config.mask_secrets(`{ "a": 1 } // ${row[0]}`).content, '{ "a": 1 } // [hidden]', row[0]);
	}

});

test('a name that ends in file without a hyphen is no path', () => {
	for (let name in [ 'passwordfile', 'secret_file' ])
		equal(config.mask_secrets(`{ "${name}": "Real99" }`).content, `{ "${name}": "${M}" }`);

	equal(config.mask_secrets('{ "Password-File": "/etc/kea/pw" }').masked, 0);
});

test('what is in order is told by what Kea reads', () => {
	let d = '<?include "/none/a.json"?>';

	equal(config.mask_secrets('@ http://user:Real99@h').withheld, true);
	equal(config.mask_secrets('{ "a": 1 "u": "http://me@h/" }').withheld, false);
	equal(config.mask_secrets('{ <?include "/none/a\\"?> ", "password": "Real99" }').withheld, true);
	equal(config.mask_known(ctx, 'bad [1] here', `"password": ${d} ]x`), 'bad [1] here');

	for (let text in [ `"password": "Real99", <?include "/none/a\\"?>`, `"password": "Real99", "keys": ${d}`,
		`"password": "Real99", ${d}, "secret": ${d}`, `{ "password": ${d} ${d} "Real99" }` ]) {
		let reply = config.mask_secrets(text);

		equal(reply.content, replace(text, 'Real99', M));
		equal(reply.withheld, false, text);
	}
});

test('of two URLs in a string nothing is left between the first user and the last host', () => {
	ok(config.forbidden(ctx, 'dhcp4', `{ "u": "http://a:${M}@i/" }`) != null);
	equal(config.mask_secrets('{ "u": "http://a:Real99@h/ http://b:Real98@i/" }').content, `{ "u": "http://a:${M}@i/" }`);
});

test('a piece of a file is found behind another one, and at the start', () => {
	let file = config.path(ctx, 'dhcp4');
	let before = fs.readfile(file);
	let piece = ctx.conf_dir + '/piece.json', whole = ctx.conf_dir + '/whole.json';
	let d = `<?include "${piece}"?>`;
	let seen = (torn, text, context) => {
		fs.writefile(piece, torn);
		fs.writefile(file, text);

		return config.read_masked(context ?? ctx, 'dhcp4');
	};
	let shows = reply => index(sprintf('%J', reply), 'Real99') >= 0;

	fs.writefile(whole, '1,');

	for (let first in [ '/none', whole ])
		ok(!shows(seen('], "password": [', `{ "a": [ <?include "${first}"?> ${d} "Real99" ] }`)), first);

	ok(!shows(seen('{ "Dhcp4": { "password": [', `${d} "Real99" ] } }`)));

	// What Kea quotes of it
	let echo = config.context({ ...ctx, validator: (name, file) => ({ valid: false, output: `${file}:1.2: bad Real99` }) });

	ok(!shows(seen('{ "Dhcp4": { "passw', `${d}ord": "Real99" } }`, echo)));

	// NUL ends no name here: a list of pairs would, and an object of them did.
	let long = `[ 1 ]${join('', map(split(sprintf('%5000s', ''), ''), () => ' '))}\0], "password": [`;

	ok(!shows(seen(long, `{ "a": [ ${d} "Real99" ] }`)));
	fs.unlink(piece);
	fs.unlink(whole);

	if (before != null)
		fs.writefile(file, before);
	else
		fs.unlink(file);
});

test('a large file with many secrets is masked in a moment', () => {
	let line = '"password": "x", // "password": //';
	let text = '{\n' + join('\n', map(split(sprintf('%4000s', ''), ''), () => line)) + '\n"a": "' + sprintf('%60000s', '') + 'b" }';
	let start = clock(true);

	equal(config.mask_secrets(text).masked, 8000);
	equal(config.forbidden(ctx, 'dhcp4', text), null);

	let whole = clock(true)[0] - start[0];

	ok(whole < 8, `${whole} seconds`);
});

// A file for the directive that is given back, and what a reader sees of a text
function piece_of(name, text) {
	fs.writefile(`${ctx.conf_dir}/${name}`, text);

	return `<?include "${ctx.conf_dir}/${name}"?>`;
}

function shown_of(text) {
	fs.writefile(file, text);

	return config.read_masked(ctx, 'dhcp4');
}

test('a file for each subnet, more than ten side by side, is no reason to show nothing', () => {
	let d = piece_of('subnet.json', '{ "subnet": "192.0.2.0/24" }');
	let reply = shown_of(`{ "Dhcp4": { "subnet4": [ ${join(', ', map(split('123456789012', ''), () => d))} ], "x-password": "Real99" } }`);

	equal([ reply.withheld, reply.masked, index(reply.content, 'Real99') ], [ false, 1, -1 ]);
});

test('the name of a secret stands in a file that another one includes', () => {
	let inner = piece_of('inner.json', '"password"');
	let outer = piece_of('outer.json', `"x-values": 1, ${inner}`);
	let reply = shown_of(`{ "Dhcp4": { "user-context": { ${outer}: "Real99" } } }`);

	equal([ reply.withheld, index(reply.content, 'Real99') ], [ false, -1 ]);
	ok(index(reply.content, `${outer}: "${M}"`) > 0, reply.content);
	ok(config.forbidden(ctx, 'dhcp4', reply.content) != null, 'nor is the mask written as the password');
});

test('a number with a sign in front is in order', () => {
	for (let number in [ '+0.5', '+.5', '+5', '+1e+3' ])
		for (let text in [ `{ "a": ${number}, "password": "Real99" }`, `{ "a": [ ${number}, ${number} ], "password": "Real99" }` ])
			equal(config.mask_secrets(text), { content: replace(text, 'Real99', M), masked: 1, withheld: false }, text);
});

test('of a secret that is a URL nothing is shown, whatever else is masked', () => {
	let url = 'https://k:v@h/T0/Real99';
	let members = { password: '"x-password": "one"', url: '"url": "http://u:p@h/"', comment: '"c": 0 /* old */', secret: `"db-secret": "${url}"` };
	let kinds = keys(members);
	let look;

	look = (list, left) => {
		if (left) {
			for (let kind in kinds)
				look([ ...list, members[kind] ], left - 1);

			return;
		}

		let text = `{ ${join(', ', list)} }`;

		equal(index(config.mask_secrets(text).content, 'Real99'), -1, text);
	};

	for (let size in [ 1, 2, 3, 4 ])
		look([], size);
});

test('a comma stands in front of a comment at the end of a large file', () => {
	let many = join(',\n', map(split(sprintf('%400s', ''), ''), () => '{ "ip-address": "192.0.2.1" }'));

	for (let tail in [ ', /* the last */', ', // the last', ',\n# the last\n', ', /* the\n last */', ' /* the last */,' ]) {
		let d = piece_of('many.json', many + tail);
		let reply = shown_of(`{ "Dhcp4": { "a": [ ${d} { "b": 1 } ], "password": "Real99" } }`);

		equal([ tail, reply.withheld, reply.masked ], [ tail, false, 1 ]);
	}
});

test('a secret is masked in what Kea says in each way it is read', () => {
	// The value stands in a file of its own.
	let d = piece_of('pin.json', '12345678');

	equal(config.mask_known(ctx, 'bad value 12345678 here', `{ "password": ${d} }`), `bad value ${M} here`);
	fs.unlink(ctx.conf_dir + '/pin.json');

	// "\\u00e9" is no escape, "\u00e9" and "\u0085" are one byte to Kea
	for (let row in [ [ 'Real\\\\u00e9\\u00e9', 'Real\\u00e9\xe9' ], [ 'Real\\u0085', 'Real\x85' ], [ 'Real\\u00E9', 'Real\xe9' ],
		// Only its first line is left, and the blank at the end of that is gone.
		[ 'Pass77 \\nabc', 'Pass77' ], [ 'Pass77\\t\\nabc', 'Pass77' ] ])
		equal(config.mask_known(ctx, `got ${row[1]}`, `{ "password": "${row[0]}" }`), `got ${M}`, row[0]);

	// Kea quotes a name as well, and a name is no secret.
	equal(config.mask_known(ctx, 'kea-dhcp4: Real99', '{ "ha-secrets": { "kea-dhcp4": "Real99" } }'), `kea-dhcp4: ${M}`);
});

test('no, yes and nothing are no secrets', () => {
	for (let value in [ 'null', 'true', 'false' ]) {
		let text = `{ "a-password": ${value}, "b": [ ${value} ], "password": "Real99" }`;

		equal(config.mask_secrets(text), { content: replace(text, 'Real99', M), masked: 1, withheld: false });
	}
});

test('a directive that cannot be read is one, also with a good one in the next line', () => {
	let good = piece_of('good.json', '"b": 1,');

	for (let broken in [ `<?include '${ctx.conf_dir}/x'?>`, '<?include "a" "b"?>' ]) {
		let text = `{ "Dhcp4": { ${broken}\n${good} "password": "Real99" } }`;

		ok(config.forbidden(ctx, 'dhcp4', text) != null, text);
		equal(config.mask_secrets(text).withheld, true, text);
	}
});

test('a NUL byte in a name hides no secret', () => {
	let text = '{ "a\0x": "1", "a\0password": "Real99" }';

	equal(index(config.mask_secrets(text).content, 'Real99'), -1);
});

test('a hidden comment is found at the end of a line of any system', () => {
	for (let text in [ '{ "a": 1 } // [hidden]\r\n', '{ "a": 1 } /* [hidden] \r\n\r\n*/\r\n', '{ "a": 1 } # [hidden] \r\n' ])
		ok(config.forbidden(ctx, 'dhcp4', text) != null, text);
});

test('the key in a file of its own is masked in what Kea says of it', () => {
	let key_file = ctx.conf_dir + '/tsig.key';
	let ddns = config.path(ctx, 'dhcp_ddns');
	let said = quoted => config.mask_known(ctx, `Incomplete input for base64: ${quoted}.`);

	config.mkdir_p(ctx.conf_dir, 0o755);
	fs.writefile(ddns, `{ "DhcpDdns": { "tsig-keys": [ { "name": "k", "algorithm": "HMAC-SHA256", "secret-file": "${key_file}" } ] } }`);

	for (let row in [ [ 'UmVhbFNlY3JldA', 'UmVhbFNlY3JldA' ], [ '  UmVhbFNlY3JldA a comment\n', 'UmVhbFNlY3JldA' ],
	                  [ 'hmac-sha256:kea-key:UmVhbFNlY3JldA', 'UmVhbFNlY3JldA' ], [ 'x:Real-Bits:rest-of-it', 'Real-Bits' ],
	                  [ 'x:y:Real:And:More', 'Real:And:More' ],
	                  // All that C++ takes for a blank ends the word, and it may be of any length.
	                  [ "\0UmVhbFNlY3JldA", 'UmVhbFNlY3JldA' ], [ "\f\vUmVhbFNlY3JldA\vmore", 'UmVhbFNlY3JldA' ], [ sprintf('%5000s', '') + 'UmVhbFNlY3JldA', 'UmVhbFNlY3JldA' ],
	                  [ replace(sprintf('%5000s', ''), ' ', 'x') + 'Tail', replace(sprintf('%5000s', ''), ' ', 'x') + 'Tail' ] ]) {
		fs.writefile(key_file, row[0]);
		equal([ row[0], said(row[1]) ], [ row[0], said(M) ]);
	}

	// Only what Kea quotes: another word of the file, or of the key, may be the name of a daemon.
	fs.writefile(key_file, 'UmVhbFNlY3JldA= key for kea-dhcp-ddns');
	equal(config.mask_known(ctx, 'kea-dhcp-ddns: started'), 'kea-dhcp-ddns: started');
	fs.unlink(key_file);
	equal(said('nothing'), 'Incomplete input for base64: nothing.');

	// The same key in the configuration
	fs.writefile(ddns, '{ "DhcpDdns": { "tsig-keys": [ { "secret": "hmac-sha512:ns1:UmVhbFNlY3JldA==" }, { "secret": "kea:Real:Pass" } ] } }');
	equal([ said('UmVhbFNlY3JldA=='), said('Real'), said('Pass'), said('kea') ], [ said(M), said(M), said(M), said('kea') ]);
	fs.writefile(ddns, '{ "DhcpDdns": { "tsig-keys": [ { "secret": "UmVhbFNlY3JldA:hmac-sha256:128\\n" } ] } }');
	equal(said('UmVhbFNlY3JldA'), said(M));
	fs.unlink(ddns);
});

// A page that found no file says so, and gets no other one in its place.
test('a file that was not there is saved for the first time, and is not written over', () => {
	for (let name in config.CONFIG_ORDER) {
		let file = config.path(ctx, name), there = fs.readfile(file);
		let content = `{ "${config.CONFIGS[name].root}": {} }`;

		fs.unlink(file);
		equal([ name, config.save(ctx, name, content, 'none').result, fs.readfile(file) ], [ name, true, content ]);

		let again = config.save(ctx, name, content + '\n', 'none');

		equal([ again.result, again.changed, fs.readfile(file) ], [ false, true, content ]);
		equal(config.save(ctx, name, content + '\n', config.revision(file)).result, true);
		fs.unlink(file);

		if (there != null)
			fs.writefile(file, there);
	}
});

test('only a file of the configuration directory may be named for a key', () => {
	let ddns = config.path(ctx, 'dhcp_ddns');
	let text = named => `{ "DhcpDdns": { "tsig-keys": [ { "name": "k", "secret-file": "${named}" } ] } }`;
	let refused = named => config.forbidden(ctx, 'dhcp_ddns', text(named)) != null;

	equal(map([ ctx.conf_dir + '/tsig.key', '/etc/shadow', ctx.conf_dir + '/../shadow', ctx.conf_dir + '/sub/key', 'shadow', '' ], refused),
		[ false, true, true, true, true, true ]);
	equal(config.forbidden(ctx, 'dhcp_ddns', replace(text('/etc/shadow'), 'secret-file', 'secret\\u002dfile')) != null, true);
	fs.symlink('/etc/shadow', ctx.conf_dir + '/link.key');
	equal(refused(ctx.conf_dir + '/link.key'), true);
	fs.unlink(ctx.conf_dir + '/link.key');

	// By way of another file
	fs.writefile(ctx.conf_dir + '/keys.json', '"secret-file": "/etc/shadow"');
	equal(config.forbidden(ctx, 'dhcp_ddns', `{ "DhcpDdns": { "tsig-keys": [ { <?include "${ctx.conf_dir}/keys.json"?> } ] } }`) != null, true);
	fs.unlink(ctx.conf_dir + '/keys.json');

	// Who set up the router chose that place, and goes on using the pages.
	fs.writefile(ddns, text('/etc/keys/ddns.key'));
	equal([ refused('/etc/keys/ddns.key'), refused('/etc/keys/other.key') ], [ false, true ]);

	// So does the other node of a pair, whose file this one does not have yet. An include
	// from elsewhere goes to no other node.
	fs.unlink(ddns);
	equal(config.save(ctx, 'dhcp_ddns', text('/etc/keys/ddns.key')).result, false);
	equal(config.save(ctx, 'dhcp_ddns', '{ <?include "/etc/keys/ddns.json"?> }', '', () => true, config.SHARED).result, false);
	equal(config.save(ctx, 'dhcp_ddns', text('/etc/keys/ddns.key'), '', () => true, config.SHARED).result, true);

	// And a backup of this file, which is no way in for anything else
	let kept = config.keep_text(ctx, 'dhcp_ddns', text('/etc/keys/former.key'));
	let foreign = config.keep_text(ctx, 'dhcp_ddns', '{ <?include "/etc/keys/ddns.json"?> }');
	let restored = (id, own) => config.restore(ctx, 'dhcp_ddns', id, null, null, own).result;

	equal([ restored(kept), restored(foreign, config.SHARED), restored(kept, config.SHARED), fs.readfile(ddns) ],
		[ false, false, true, text('/etc/keys/former.key') ]);

	for (let id in map(config.list_backups(ctx, 'dhcp_ddns').items, entry => entry.id))
		fs.unlink(`${ctx.backup_dir}/kea-dhcp-ddns.${id}.conf`);

	fs.unlink(ddns);
});

test('a first save does not go over a file that somebody made meanwhile', () => {
	let ddns = config.path(ctx, 'dhcp_ddns');
	let busy = { ...ctx, validator: () => {
		fs.writefile(ddns, 'of somebody else');

		return { valid: true, output: '' };
	} };

	fs.unlink(ddns);
	equal([ config.save(busy, 'dhcp_ddns', '{ "DhcpDdns": {} }', 'none').changed, fs.readfile(ddns) ], [ true, 'of somebody else' ]);
	fs.unlink(ddns);
});

test('a part of a secret in the log is masked as well', () => {
	for (let row in [ [ '"http://admin:Xy7secret/Tail99@192.0.2.1:8000/"', 'invalid port number Xy7secret in it' ],
	                  [ '"http://admin:aZ/9 q@192.0.2.1:8000/"', 'bad aZ/9 q' ],
	                  [ '"http://admin:a\\tb/c9@192.0.2.1:8000/"', 'bad a\tb/c9' ] ]) {
		let text = `{ "url": ${row[0]} }`;

		equal([ row[0], index(config.mask_known(ctx, row[1], text), M) >= 0 ], [ row[0], true ]);
		equal([ row[0], config.mask_secrets(text).masked ], [ row[0], 1 ]);
	}

	equal(config.mask_known(ctx, 'line 2: Hunter99', '{ "password": "Real\\nHunter99\\u0000tail" }'), 'line 2: Hunter99');
	equal(config.mask_known(ctx, 'out of range: 123456789012345678901', '{ "password": 123456789012345678901 }'), `out of range: ${M}`);
});

// A secret of one letter would be taken out of each line, and give away what it is.
test('a secret of a few signs does not spoil the log', () => {
	let line = 'Dec 28 10:03:14 kea-dhcp4[2411]: INFO lease 192.0.2.10 for 1 hour, port 8000';

	for (let text in [ '{ "password": "Winter:1" }', '{ "password": "a:kea:10" }', '{ "basic-auth-password": "1:2:3" }',
	                   '{ "url": "http://admin:k/9sdf@192.0.2.1:8000/" }', '{ "url": "http://admin:/1@192.0.2.1:8000/" }',
	                   '{ "password": "kea" }', '{ "password": "1" }', '{ "password-changed": 2411, "secret-version": 1 }', '{ "secrets": { "kea-dhcp4": "x", "a": 1 } }' ])
		equal([ text, config.mask_known(ctx, line, text) ], [ text, line ]);

	equal(config.mask_known(ctx, 'no such user Winter:1', '{ "password": "Winter:1" }'), `no such user ${M}`);
	// Kea takes the secret of a TSIG key apart, and no password.
	equal(config.mask_known(ctx, 'in Winter', '{ "password": "Winter:1" }'), 'in Winter');
	equal(config.mask_known(ctx, 'in Winter', '{ "secret": "Winter:1" }'), `in ${M}`);
	// A secret of two lines joins no lines of the log.
	equal(config.mask_known(ctx, [ 'a Real99', 'Hunter b' ], '{ "password": "Real99\\nHunter" }'), [ `a ${M}`, 'Hunter b' ]);
});

test('files are included as deep as Kea goes', () => {
	let chain = deep => {
		for (let i = 1; i <= deep; i++)
			fs.writefile(`${ctx.conf_dir}/d${i}.json`, i < deep ? `<?include "${ctx.conf_dir}/d${i + 1}.json"?>` : '"password": "Real99"');

		let reply = shown_of(`{ "Dhcp4": { <?include "${ctx.conf_dir}/d1.json"?> } }`);

		return [ reply.withheld, reply.masked ];
	};

	equal([ chain(11), chain(12)[0] ], [ [ false, 0 ], true ]);

	for (let i = 1; i <= 12; i++)
		fs.unlink(`${ctx.conf_dir}/d${i}.json`);
});

test('a large file without a secret is not gone through sign by sign', () => {
	let entries = map(split(sprintf('%1999s', ''), ''), (x, i) => sprintf('{ "ip-address": "192.0.2.1", "hw-address": "02:00:00:00:%02x:%02x" }', i / 256, i % 256));
	// The best of three, since a machine has other things to do as well
	let ms = text => {
		let best = null;

		for (let i = 0; i < 3; i++) {
			let start = clock(true), reply = shown_of(`{ "Dhcp4": { "reservations": [ ${piece_of('many.json', text)} ] } }`), end = clock(true);
			let took = (end[0] - start[0]) * 1000 + (end[1] - start[1]) / 1000000;

			equal([ reply.withheld, reply.masked ], [ false, 0 ]);
			best = best == null ? took : min(best, took);
		}

		return best;
	};
	let slow = ms(join(',\n', entries) + '\n/* "password": it is told of here */');

	for (let text in [ '# many\n' + join(',\n', entries), join(',\n', entries) + ' // the last', join(',\n', entries) + '\n// the last\n', join(', ', entries), sprintf('%9000s', '') ]) {
		let took = ms(text);

		ok(took < slow / 2, `${took} ms, and ${slow} ms sign by sign`);
	}

	fs.unlink(ctx.conf_dir + '/many.json');
});

test('a warning shows a reader no password of a URL', () => {
	let url = 'http://admin:Real99@192.0.2.1';
	let before = fs.readfile(file);

	fs.mkdir(root + '/sbin');
	fs.writefile(file, sprintf('{ "Dhcp4": { "lease-database": { "type": "memfile", "name": "/tmp/%s/a.csv" }, "loggers": [ { "name": "%s", "output-options": [ { "output": "/tmp/%s/log" } ] } ] } }', url, url, url));

	let bin = config.binary(ctx, 'dhcp4'), there = fs.access(bin);

	if (!there) {
		fs.writefile(bin, '');
		fs.chmod(bin, 0o755);
	}

	for (let found in [ config.read_masked(ctx, 'dhcp4').warnings, config.validate_all(ctx).dhcp4.warnings ]) {
		equal(map(found, item => item.code), [ 'lease-path', 'log-path' ]);
		equal(index(sprintf('%J', found), 'Real99'), -1);
		equal(found[0].value, `/tmp/http://admin:${M}@192.0.2.1/a.csv`);
	}

	// Who may change the file sees it as it is.
	equal(config.read(ctx, 'dhcp4').warnings[1].logger, url);

	if (!there)
		fs.unlink(bin);

	fs.writefile(file, before);
});

test('a file that masking makes too long for an answer is not shown', () => {
	let before = fs.readfile(file);
	// As few as it takes: each of them needs memory, and a test machine has little.
	let line = join('', map(split(sprintf('%72000s', ''), ''), () => '#\n'));

	for (let row in [ [ '{ "a": 1 }', true ], [ '{ "secret": "Real99" }', false ] ]) {
		fs.writefile(file, line + row[0]);
		equal([ config.read(ctx, 'dhcp4').result, config.read_masked(ctx, 'dhcp4').result ], [ true, row[1] ]);
	}

	equal(config.read_masked(ctx, 'dhcp4'), { result: false, error: 'the file is too large to be shown', path: file });
	fs.writefile(file, before);
});

test('what Kea says is cut when it is very long', () => {
	let own = config.context({ root: root + '/long', run_dir: root + '/long/run', sbin_dir: root + '/long/sbin' });

	for (let dir in [ own.conf_dir, own.sbin_dir ])
		config.mkdir_p(dir, 0o755);

	fs.writefile(config.path(own, 'ctrl_agent'), '{ "a": 1 }');
	fs.writefile(config.binary(own, 'ctrl_agent'), '#!/bin/sh\nhead -c 100000 /dev/zero | tr "\\0" x\n');
	fs.chmod(config.binary(own, 'ctrl_agent'), 0o755);

	let reply = config.read(own, 'ctrl_agent');

	equal([ reply.valid, length(reply.validation), substr(reply.validation, -6) ], [ true, 32 * 1024 + 6, '\n[...]' ]);
});

test('a large included file that is a secret itself is looked at', () => {
	let own = config.context({ ...ctx, root: root + '/large' });
	let pad = sprintf('%5000s', '');
	let big = own.conf_dir + '/big.json';
	let ddns = config.path(own, 'dhcp_ddns');
	let line = '2026-12-29 08:00:00.000 ERROR not in base64 char set: BigKey99! in 10.0.0.1';
	let echo = config.context({ ...own, validator: () => ({ valid: false, output: line }) });
	let shown = `2026-12-29 08:00:00.000 ERROR not in base64 char set: ${M} in 10.0.0.1`;
	let hidden = 'the file has an error [hidden]';

	config.mkdir_p(own.conf_dir, 0o755);

	// The value, an object or a list with it, and the inside of one
	for (let row in [
		[ `${pad}"BigKey99!"\n`, '<?include "%s"?>' ],
		[ `"BigKey99!"\n${pad}# old\n`, '<?include "%s"?>' ],
		[ `${pad}[ "BigKey99!" ]\n`, '<?include "%s"?>' ],
		[ `${pad}{ "member99": "BigKey99!" }\n`, '<?include "%s"?>' ],
		[ `${pad}"x", "BigKey99!"\n`, '[ <?include "%s"?> ]' ],
		[ `${pad}"member99": "BigKey99!"\n`, '{ <?include "%s"?> }' ],
		[ `${pad}"BigKey99!"\n`, '{ "member99": { "member98": <?include "%s"?> } }' ]
	]) {
		fs.writefile(big, row[0]);
		fs.writefile(ddns, `{ "DhcpDdns": { "tsig-keys": [ { "name": "k", "secret": ${sprintf(row[1], big)} } ] } }\n`);

		equal(config.read_masked(echo, 'dhcp_ddns').validation, hidden, row[1] + trim(row[0]));
		equal(config.mask_known(own, line), shown);
	}

	// One file for the secret, and once more where it is none
	fs.writefile(big, `${pad}"BigKey99!"\n`);
	fs.writefile(ddns, `{ "DhcpDdns": { "user-context": { "a": <?include "${big}"?> }, "tsig-keys": [ { "secret": <?include "${big}"?> } ] } }\n`);
	equal(config.mask_known(own, line), shown);

	// The name of a file for a key
	for (let named in [ '/etc/shadow', own.api_password ]) {
		fs.writefile(big, `${pad}"${named}"\n`);
		ok(config.forbidden(own, 'dhcp_ddns', `{ "DhcpDdns": { "tsig-keys": [ { "secret-file": <?include "${big}"?> } ] } }\n`) != null, named);
	}

	// A password in it, or in a URL, hides what is said in the comments around it.
	for (let inner in [ '{ "password": "Inner99" }', '{ "url": "http://admin:Inner99@192.0.2.1/" }' ]) {
		for (let space in [ pad, '' ]) {
			fs.writefile(big, `${space}${inner}\n`);
			fs.writefile(ddns, `{ "DhcpDdns": { "user-context": <?include "${big}"?> } } // was Before99\n`);

			let seen = config.read_masked(own, 'dhcp_ddns');

			equal([ seen.withheld, seen.content ], [ false, `{ "DhcpDdns": { "user-context": <?include "${big}"?> } } // [hidden]\n` ], inner);
			equal(config.mask_known(own, 'bad: Inner99'), `bad: ${M}`);
		}
	}

	rm_rf(own.root);
});

test('a large included file is in order only when it is to Kea', () => {
	let pad = sprintf('%5000s', '');
	let big = ctx.conf_dir + '/big.json';
	let doc = `{ "Dhcp4": { "user-context": { "password": "Real99", "a": <?include "${big}"?> } } }\n`;

	for (let row in [
		[ '"a b"', false ], [ `"it's"`, false ], [ '"a\\"b\\\\"', false ], [ `"x" // it's "one`, false ], [ '# "\n"x"', false ], [ '"x",\r\n"y"', null ],
		[ '"a//b"', false ], [ '"a\nb"', true ], [ "'a b'", true ], [ `'"a"'`, true ], [ '"a\tb"', false ], [ '"a\rb"', true ], [ '"a\0b"', true ], [ '"x', true ],
		[ '1\0, 2', true ], [ '/* // */ "a\nb" /* " */', true ], [ '"a\\"//b\nc" // "', true ], [ '"a//b\nc"', true ], [ '/* " */ "x" /* \' */', false ]
	]) {
		fs.writefile(big, `${pad}${row[0]}\n`);

		if (row[1] != null)
			equal(config.mask_secrets(doc).withheld, row[1], sprintf('%J', row[0]));
	}

	fs.unlink(big);
});

test('an address in brackets is no user of a URL, and a user in brackets is', () => {
	for (let row in [
		[ 'http://[::1]:Real99@192.0.2.1/', `http://[:${M}@192.0.2.1/` ],
		[ 'http://[dead]:Real99@192.0.2.1/', `http://[dead]:${M}@192.0.2.1/` ],
		[ 'http://[]:Real99@192.0.2.1/', `http://[]:${M}@192.0.2.1/` ],
		[ 'http://[fe80::1%eth0]:Real99@192.0.2.1/', `http://[fe80:${M}@192.0.2.1/` ],
		[ 'http://[::1]:8001@192.0.2.1/', `http://[:${M}@192.0.2.1/` ],
		[ 'http://[ab:cd]@192.0.2.1/', `http://[ab:${M}@192.0.2.1/` ],
		[ 'http://[::1]x:Real99@192.0.2.1/', `http://[:${M}@192.0.2.1/` ],
		[ 'http://[::1] a:Real99@192.0.2.1/', `http://[:${M}@192.0.2.1/` ],
		[ 'http://[2001:db8::1]:8001/path user@example.org' ], [ 'http://[2001:db8::1]/path user@example.org' ],
		[ 'http://[fe80::1%eth0]:8001/ user@example.org' ], [ 'http://[2001:db8::1] user@example.org' ],
		[ 'http://[2001:db8::1]:8001', ], [ 'user@example.org http://[2001:db8::1]:8001' ]
	]) {
		let masked = config.mask_secrets(sprintf('{ "u": %J }\n', row[0]));

		equal(jsonc.parse(masked.content).config.u, row[1] ?? row[0], row[0]);

		// Between two blanks nobody can tell more of a message.
		if (index(row[0], ' ') < 0)
			equal(config.mask_known(ctx, `x ${row[0]} y`), `x ${row[1] ?? row[0]} y`);
	}
});

test('a text with thousands of URLs takes no longer than its size', () => {
	let many = (one, count) => join('', map(split(sprintf(`%${count}s`, ''), ''), () => one));
	let took = text => {
		let from = clock(true);

		config.mask_secrets(sprintf('{ "u": %J }\n', text));

		let to = clock(true);

		return (to[0] - from[0]) * 1000 + (to[1] - from[1]) / 1000000;
	};

	for (let one in [ 'http://a:80/', 'http://a:80/ ', 'http://a:b@ ', 'http://a:80@ ', 'http://[::1]:80/' ]) {
		let few = took(many(one, 1000) + '@'), more = 1e9, limit = 24 * max(few, 5);

		// Eight times the size, and sixty-four times the time if each looks at all the others.
		// The clock goes on while a virtual machine stands still, so the best of three counts.
		for (let i = 0; i < 3 && more >= limit; i++)
			more = min(more, took(many(one, 8000) + '@'));

		ok(more < limit, sprintf('%s: %d ms and %d ms', one, few, more));
	}
});

test('a short part of a key does not spoil the log, and a longer one is masked', () => {
	let line = 'Dec 29 08:00:00 kea-dhcp4[2411]: INFO lease 192.0.2.10 started in e1, digestbits';
	let doc = secret => sprintf('{ "DhcpDdns": { "tsig-keys": [ { "name": "k", "algorithm": "HMAC-SHA256", "secret": %J } ] } }', secret);

	for (let secret in [ 'myname:e:1', 'myname:e', 'myname::', 'abc:192:168', 'e:1\n1', 'myname: e : 1 ' ])
		equal(config.mask_known(ctx, line, doc(secret)), line, secret);

	equal(config.mask_known(ctx, 'x algorithm y 12345 z', doc('myname:algorithm:12345')), `x ${M} y ${M} z`);
});

test('a file that is too large for an answer is not sent', () => {
	let own = config.context({ ...ctx, root: root + '/huge', validator: () => ({ valid: true, output: '' }) });
	let file = config.path(own, 'dhcp4');

	config.mkdir_p(own.conf_dir, 0o755);

	for (let row in [ [ config.MAX_SHOWN - 3, true ], [ config.MAX_SHOWN, false ] ]) {
		fs.writefile(file, '{}' + sprintf(`%${row[0]}s`, '') + '\n');

		for (let how in [ config.read, config.read_masked ])
			equal([ row[0], how(own, 'dhcp4').result ], row);
	}
});

test('the masked text keeps its lines', () => {
	for (let content in [ '{ "secrets": {\n "a": "x",\n "b": 1\n},\n "c": 1 }\n', '{ "secret": [\n"a"\n\n], "c": 1 }', '/* a\0b\nc\n*/ { "password": "x" }\n',
		'{ "a": 1, # x\n"secret":\n"b" }\n' ]) {
		let found = config.mask_secrets(content);

		equal([ found.withheld, length(split(found.content, '\n')) ], [ false, length(split(content, '\n')) ], content);
		equal(config.mask_secrets(found.content).content, found.content, content);
		equal(jsonc.parse(found.content).config?.c, 1 == index(content, '*') ? null : jsonc.parse(content).config?.c);
	}
});

test('a large included file may end with the name of a member', () => {
	let big = piece_of('big.json', sprintf('%5000s', '') + '"valid-lifetime"');
	let text = `{ "Dhcp4": { ${big}: 4000, "password": "Real99" } }`;

	equal(config.mask_secrets(text), { content: replace(text, 'Real99', M), masked: 1, withheld: false });
	fs.unlink(ctx.conf_dir + '/big.json');
});

test('secrets in secrets take no longer than their size', () => {
	let nested = depth => join('', map(split(sprintf(`%${depth}s`, ''), ''), () => '{"secret":')) + '1' + replace(sprintf(`%${depth}s`, ''), / /g, '}');
	let from = clock(true);

	equal(config.mask_secrets(nested(3000)).withheld, true, 'deeper than the JSON reader goes');

	let to = clock(true);

	ok(to[0] - from[0] < 4, sprintf('%d s', to[0] - from[0]));
});

test('the run_script hook is found however its library is written', () => {
	for (let library in [ '/usr/lib/kea/hooks/libdhcp_run_script.so', '/usr/lib/kea/hooks/libdhcp_run_script.so\\u0000x', ' /x/libdhcp_run_script.so\\n\\u0000/y', '/a\\n/libdhcp_run_script.so' ])
		ok(config.forbidden(ctx, 'dhcp4', `{ "Dhcp4": { "hooks-libraries": [ { "library": "${library}", "parameters": { "name": "/etc/shadow" } } ] } }`) != null, library);
});

test('the file with the API password is no file for a key', () => {
	let refused = named => config.forbidden(ctx, 'dhcp_ddns',
		`{ "DhcpDdns": { "tsig-keys": [ { "name": "k", "secret-file": "${named}" } ] } }`) != null;
	let there = config.is_file(ctx.api_password);

	for (let i = 0; i < 2; i++) {
		for (let way in [ '/kea-api-password', '//kea-api-password', '/./kea-api-password', '/x/../kea-api-password',
			'/tsig.key\\u0000', '/tsig.key\\n', '/kea-api-password\\u0000', '/kea-api-password\\u0000x', '/kea-api\\u002dpassword', '/kea-api-password/', '/..', '/' ])
			equal(refused(ctx.conf_dir + way), true, way);

		equal([ refused(ctx.conf_dir + '/tsig.key'), refused(ctx.conf_dir + '/kea-api-password.key') ], [ false, false ]);

		if (there || i)
			break;

		fs.writefile(ctx.api_password, 'Api99\n');
	}

	if (!there)
		fs.unlink(ctx.api_password);
});

rm_rf(root);
done();
