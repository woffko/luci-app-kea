'use strict';

// What a node of a pair does to ha-cluster, with a configuration of its own
// in a temporary directory. Needs the ucode "uci" module, so it runs on
// OpenWrt; ha-cluster itself is not needed.

import * as fs from 'fs';
import { cursor } from 'uci';
import { test, equal, ok, tmpdir, rm_rf, done } from '../lib.uc';
import * as config from 'luci.kea.config';
import * as node from 'luci.kea.node';
import * as service from 'luci.kea.service';

const root = tmpdir();
const PEER = "config peer\n\toption address '10.0.0.2'\n";
const DUMP = [ { l3_device: 'br-lan', 'ipv4-address': [ { address: '10.0.0.1', mask: 24 } ],
	'ipv6-prefix-assignment': [ { address: 'fd00:1::', mask: 60, 'local-address': { address: 'fd00:1::1', mask: 60 } } ] } ];
const GROUP = "config sync_group 'dhcp'\n\tlist config_files 'dhcp'\n";

let count = 0;

function with_cluster(content) {
	let base = `${root}/${++count}`;

	config.mkdir_p(base + '/etc/config', 0o755);
	fs.writefile(base + '/etc/config/ha-cluster', "config global 'config'\n\toption enabled '1'\n\toption dhcp_backend 'kea'\n" + content);

	return config.context({ root: base, uci_dir: base + '/etc/config', run_dir: base + '/run',
		service_list: () => ({}), network_dump: () => ({ interface: DUMP }) });
}

function groups(ctx) {
	let found = [];

	cursor(ctx.uci_dir, ctx.root + '/none').foreach('ha-cluster', 'sync_group', section => push(found, section['.name']));

	return found;
}

// As on a system that was just started
rm_rf('/var/run/luci-app-kea/no-delta');

test('the shared file is added to what ha-cluster passes on, once', () => {
	let ctx = with_cluster(PEER + GROUP);

	ok(node.enlist(ctx));
	equal(groups(ctx), [ 'dhcp', 'kea' ]);
	equal(cursor(ctx.uci_dir, root + '/none').get('ha-cluster', 'kea', 'config_files'), [ 'kea-pair' ]);
	ok(!node.enlist(ctx));
});

test('nothing is added without a partner, or where no file is passed on at all', () => {
	for (let content in [ GROUP, PEER, PEER + GROUP + "\toption enabled '0'\n",
	                      GROUP + PEER + "\toption vrrp_only '1'\n" ]) {
		let ctx = with_cluster(content);

		ok(!node.enlist(ctx), content);
		ok(!('kea' in groups(ctx)), content);
	}
});

test('a cluster that is switched off or serves DHCP with dnsmasq is left alone', () => {
	for (let change in [ "\toption enabled '0'\n", "\toption dhcp_backend 'dnsmasq'\n" ]) {
		let ctx = with_cluster(change + PEER + GROUP);

		ok(!node.enlist(ctx), change);
		equal(groups(ctx), [ 'dhcp' ]);
	}

	// Kea is one of a pair there already
	let ctx = with_cluster("\toption dhcp_backend 'dnsmasq'\n" + PEER + GROUP);

	config.mkdir_p(ctx.conf_dir, 0o755);
	fs.writefile(config.path(ctx, 'dhcp4'), sprintf('%J', { Dhcp4: { 'hooks-libraries': [ { library: 'libdhcp_ha.so',
		parameters: { 'high-availability': [ { 'this-server-name': 'one', peers: [ { name: 'one' }, { name: 'two' } ] } ] } } ] } }));
	ok(node.enlist(ctx));
});

test('a section that has the name for something else stays what it is', () => {
	let ctx = with_cluster(PEER + GROUP + "config vip 'kea'\n\toption address '10.0.0.254'\n");

	ok(node.enlist(ctx));

	let uci = cursor(ctx.uci_dir, ctx.root + '/none');

	equal([ uci.get('ha-cluster', 'kea'), uci.get('ha-cluster', 'kea', 'address') ], [ 'vip', '10.0.0.254' ]);
	equal(groups(ctx), [ 'dhcp', 'kea2' ]);
	ok(node.delist(ctx));
	equal(groups(ctx), [ 'dhcp' ]);
	ok(!node.delist(ctx));
});

test('removal leaves the groups of somebody else in place, without the shared file', () => {
	for (let extra in [ '', "\toption enabled '0'\n", "\toption managed_by 'luci-app-kea'\n\toption enabled '1'\n\toption custom '1'\n",
	                    "\tlist config_files 'dhcp'\n" ]) {
		let ctx = with_cluster(PEER + GROUP + "config sync_group 'mine'\n\tlist config_files 'kea-pair'\n" + extra);

		ok(node.delist(ctx));
		equal(groups(ctx), [ 'dhcp', 'mine' ]);

		let uci = cursor(ctx.uci_dir, ctx.root + '/none');

		equal(uci.get('ha-cluster', 'mine', 'config_files'), index(extra, 'dhcp') > 0 ? [ 'dhcp' ] : null);
		equal(uci.get('ha-cluster', 'mine', 'custom'), index(extra, 'custom') > 0 ? '1' : null);
		ok(!node.delist(ctx));
	}
});

test('the group that 0.17.0 made, without a mark, goes as well', () => {
	let ctx = with_cluster(PEER + GROUP + "config sync_group 'kea'\n\toption enabled '1'\n\tlist config_files 'kea-pair'\n");

	ok(node.delist(ctx));
	equal(groups(ctx), [ 'dhcp' ]);
});

test('only the group made for the pair goes with the package, whatever others are called', () => {
	let ctx = with_cluster(PEER + GROUP + "config sync_group 'kea2'\n\toption enabled '1'\n\tlist config_files 'kea-pair'\n" +
		"\tlist config_files 'my-own'\nconfig sync_group 'kea3'\n\toption enabled '1'\n\toption managed_by 'luci-app-kea'\n\tlist config_files 'kea-pair'\n");

	ok(node.delist(ctx));
	equal(groups(ctx), [ 'dhcp', 'kea2' ]);
	equal(cursor(ctx.uci_dir, ctx.root + '/none').get('ha-cluster', 'kea2', 'config_files'), [ 'my-own' ]);
});

test('a virtual address that is switched off is one like any other', () => {
	let ctx = with_cluster(PEER + "config vip\n\toption enabled '0'\n\toption address '10.0.0.1/24'\n");

	fs.writefile(ctx.uci_dir + '/network', "config interface 'lan'\n\toption proto 'static'\n" +
		"\toption device 'br-lan'\n\toption ipaddr '10.0.0.1/24'\n");
	equal(map(node.env(ctx).own().addresses, entry => entry.address), [ '10.0.0.1', 'fd00:1::1' ]);
});

test('virtual addresses never count as local regardless of the address source', () => {
	let ctx = with_cluster(PEER + "config vip\n\toption address '10.0.0.1/24'\n\toption address6 'fd00:1:0::1/60'\n");

	fs.writefile(ctx.uci_dir + '/network', "config interface 'lan'\n\toption proto 'static'\n" +
		"\toption device 'br-lan'\n\toption ipaddr '10.0.0.1/24'\n");
	equal(node.env(ctx).own().addresses, []);
});

test('a cluster that was stopped is not taken for a running one', () => {
	let ctx = with_cluster(PEER + GROUP);

	ok(!node.cluster_runs({ ...ctx, service_list: () => ({}) }));
	ok(!node.cluster_runs({ ...ctx, service_list: () => ({ 'ha-cluster': { instances: { keepalived: { running: false } } } }) }));
	ok(node.cluster_runs({ ...ctx, service_list: () => ({ 'ha-cluster': { instances: { keepalived: { running: true } } } }) }));
});

test('own addresses: one of a delegated prefix is, a virtual link-local one is not', () => {
	let ctx = with_cluster(PEER + "config vip\n\toption address6 'fe80::1'\n");

	config.mkdir_p(ctx.root + '/proc/net', 0o755);
	fs.writefile(ctx.root + '/proc/net/if_inet6', join('\n', [
		'fe800000000000000000000000000001 02 40 20 80   br-lan',
		'fe80000000000000021122fffe334455 02 40 20 80   br-lan', '' ]));
	equal(map(node.env(ctx).own().addresses, entry => entry.address), [ '10.0.0.1', 'fd00:1::1', 'fe80::211:22ff:fe33:4455' ]);
});

test('switches of Kea nobody has committed yet are neither read nor committed', () => {
	let ctx = with_cluster(PEER + GROUP);

	fs.writefile(ctx.uci_dir + '/kea', "config service 'dhcp6'\n\toption disabled '1'\nconfig service 'dhcp4'\n");
	config.mkdir_p(ctx.root + '/delta', 0o700);

	let theirs = cursor(ctx.uci_dir, ctx.root + '/delta');

	theirs.set('kea', 'dhcp4', 'disabled', '1');
	theirs.set('kea', 'dhcp6', 'disabled', '0');
	theirs.save('kea');

	let env = node.env({ ...ctx, uci_savedir: ctx.root + '/delta' });

	equal([ env.services().dhcp6, env.daemon('dhcp4').enabled ], [ false, true ]);
	ok(env.set_service('ctrl_agent', true));
	equal(cursor(ctx.uci_dir, ctx.root + '/none').get('kea', 'dhcp4', 'disabled'), null);
});

test('the end of the processes of a service is waited for, and only of those', () => {
	let instances = { owsync: { running: true, pid: 71 }, keepalived: { running: true, pid: 72 }, old: { running: false, pid: 73 } };
	let ctx = { ...with_cluster(PEER + GROUP), service_list: name => ({ [name]: { instances } }) };

	equal([ node.processes(ctx, 'ha-cluster', 'owsync'), node.processes(ctx, 'ha-cluster'), node.processes(ctx, 'ha-cluster', 'old') ],
		[ [ 71 ], [ 71, 72 ], [] ]);

	config.mkdir_p(ctx.root + '/proc/71', 0o755);
	ok(node.ended(ctx, [], 'owsync'));
	ok(node.ended(ctx, [ 71, 72 ], 'owsync'));

	// Another program may have got the number since.
	fs.writefile(ctx.root + '/proc/71/cmdline', '/usr/sbin/crond\0-f\0');
	ok(node.ended(ctx, [ 71 ], 'owsync'));

	let begin = service.uptime();

	fs.writefile(ctx.root + '/proc/71/cmdline', '/usr/bin/owsync\0daemon\0');
	system(`(sleep 1; rm ${ctx.root}/proc/71/cmdline) >/dev/null 2>&1 &`);
	ok(node.ended(ctx, [ 71 ], 'owsync'));
	ok(service.uptime() - begin >= 0.8, 'it was waited for');
});

test('the shared file is passed on when the list of the running owsync has it', () => {
	let ctx = with_cluster(PEER + GROUP);

	config.mkdir_p(ctx.root + '/var/run/ha-cluster', 0o755);

	for (let conf, expected in { '': false, 'include=dhcp\n': false, 'include=dhcp\ninclude=kea-pair\n': true, 'include=kea*\n': true,
	                             'include=kea*\nexclude=kea-pair\n': false }) {
		fs.writefile(ctx.root + '/var/run/ha-cluster/owsync.conf', 'port=4321\n' + conf);
		equal(node.passed_on(ctx), expected, conf);
	}
});

test('a group that was switched off, a pattern and an exclusion are left as they are', () => {
	for (let content in [ PEER + GROUP + "config sync_group 'mine'\n\toption enabled '0'\n\tlist config_files 'kea-pair'\n",
	                      PEER + "config sync_group 'all'\n\tlist config_files 'kea*'\n",
	                      PEER + GROUP + "config exclude\n\tlist file 'kea-pair'\n" ]) {
		let ctx = with_cluster(content);

		ok(!node.enlist(ctx), content);
		ok(!('kea' in groups(ctx)), content);
	}
});

test('a node that joins a cluster changes and passes on nothing until it has joined', () => {
	let ctx = with_cluster("\toption sync_join '1'\n" + PEER + GROUP);

	ok(node.joining(ctx));
	ok(!node.enlist(ctx));
	equal([ node.env(ctx).transport(), node.env(ctx).push() ], [ 'joining', false ]);

	ctx = with_cluster("\toption sync_join '0'\n" + PEER + GROUP);
	ok(!node.joining(ctx));
	ok(node.enlist(ctx));
});

test('a change somebody has not committed is not committed along', () => {
	let ctx = with_cluster(PEER + GROUP);

	config.mkdir_p(root + '/delta', 0o700);

	let theirs = cursor(ctx.uci_dir, root + '/delta');

	theirs.set('ha-cluster', 'config', 'enabled', '0');
	theirs.save('ha-cluster');

	let open = { ...ctx, uci_savedir: root + '/delta' };

	ok(node.enlist(open));
	equal(cursor(ctx.uci_dir, root + '/none').get('ha-cluster', 'config', 'enabled'), '1');
});

test('the note on what Kea was told to read is given as it was made', () => {
	let ctx = with_cluster(PEER + GROUP);

	ctx = { ...ctx, lock_file: ctx.root + '/run/lock' };
	config.mkdir_p(ctx.root + '/run', 0o755);

	let path = config.path(ctx, 'dhcp4');

	config.mkdir_p(fs.dirname(path), 0o755);
	fs.writefile(path, '{ "Dhcp4": {} }');

	let note = files => fs.writefile(ctx.root + '/run/kea-asked', sprintf('%J', { at: 1, files }));
	let asked = () => node.env(ctx).asked('dhcp4');

	equal(asked(), null);

	note({ dhcp4: config.revision(path) });
	equal(asked().sig, config.revision(path));

	// When it was first told, and what whoever asked looks after
	equal([ asked().at, asked().since, asked().watched ], [ 1, 1, false ]);
	fs.writefile(ctx.root + '/run/kea-asked', sprintf('%J', { at: 9, files: {}, since: { dhcp4: 4 }, watched: [ 'dhcp4' ] }));
	equal([ asked().at, asked().since, asked().watched, node.env(ctx).asked('dhcp6').since, node.env(ctx).asked('dhcp6').watched ],
		[ 9, 4, true, 9, false ]);

	// 0.17.0 left out the contents, which may have changed since: that must
	// not be taken for the file of now.
	note({ dhcp4: config.stat_revision(path) });
	equal(asked().sig, config.stat_revision(path));

	// No file then, and none now
	fs.unlink(path);
	note({ dhcp4: '' });
	equal(asked().sig, '');
});

test('the start of a process and a request to read the files are told apart within one second', () => {
	let base = with_cluster(PEER + GROUP).root;
	let pid = null;
	let ctx = config.context({ root: base, uci_dir: base + '/etc/config', run_dir: base + '/run',
		service_list: () => ({ kea: { instances: { dhcp4: { running: true, pid } } } }), network_dump: () => ({ interface: DUMP }) });
	let begin = () => {
		let shell = fs.popen('sleep 9 >/dev/null 2>&1 & echo $!');
		let found = +trim(shell.read('all'));

		shell.close();

		return found;
	};

	for (let dir in [ base + '/etc/init.d', base + '/run', fs.dirname(ctx.lock_file), ctx.conf_dir ])
		config.mkdir_p(dir, 0o755);

	fs.writefile(base + '/etc/init.d/kea', '#!/bin/sh\nexit 0\n');
	fs.chmod(base + '/etc/init.d/kea', 0o755);

	// All of it in one second
	while (clock(true)[1] > 100000000)
		sleep(20);

	let second = clock(true)[0];
	let before = begin();

	sleep(150);
	equal(service.init_action(ctx, 'reload').result, true);
	sleep(150);

	let after = begin();
	let env = node.env(ctx);
	let asked = env.asked('dhcp4');

	pid = before;
	let former = env.daemon('dhcp4').started;
	pid = after;
	let latter = env.daemon('dhcp4').started;

	system(`kill ${before} ${after}`);
	ok(former < asked.at && asked.at < latter, sprintf('%J', [ former, asked.at, latter ]));
	ok(latter - former < 2, 'both from one clock');
	ok(former >= second - 0.02 && asked.ago > 0 && asked.ago < 2, sprintf('%J', [ second, asked ]));
	pid = null;
	equal(env.daemon('dhcp4').started, null);
});

test('the clock is ahead of the time since the start by the same at every look', () => {
	let env = node.env(with_cluster(PEER));
	let first = env.offset();
	let apart = (one, two) => max(one - two, two - one);

	ok(first != null && apart(first, time() - service.uptime()) < 2, `${first}`);

	for (let i = 0; i < 20; i++) {
		sleep(20);

		let now = env.offset();

		ok(now == null || apart(now, first) < 0.2, `${first} ${now}`);
	}
});

rm_rf(root);
done();
