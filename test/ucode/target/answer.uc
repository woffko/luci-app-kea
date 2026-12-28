'use strict';

// How Kea writes in its answer what it read from its file. The service of a pair
// looks there for what a change brought, and a way of writing it does not know
// would leave a change "not applied" that Kea has read. Two servers of this test's
// own run for that, without an interface, in a directory of their own.
// Needs Kea and the ucode "socket" module, so it runs on OpenWrt.

import * as fs from 'fs';
import { test, equal, tmpdir, rm_rf, done } from '../lib.uc';
import * as config from 'luci.kea.config';
import * as pairing from 'luci.kea.pairing';
import * as runtime from 'luci.kea.runtime';

const root = tmpdir();
const ctx = config.context({ root });
const HOOK = '/usr/lib/kea/hooks/libdhcp_lease_cmds.so';

config.mkdir_p(ctx.conf_dir, 0o755);
config.mkdir_p(root + '/run', 0o750);

for (let name in [ 'dhcp4', 'dhcp6' ]) {
	let six = name == 'dhcp6';
	let family = six ? 6 : 4;
	let binary = config.CONFIGS[name].binary;
	let file = config.path(ctx, name);
	let part = config.CONFIGS[name].root;
	let subnets = 'subnet' + family;
	let either = (four, other) => six ? other : four;

	let made = change => {
		let all = {
			'interfaces-config': { interfaces: [] },
			'control-socket': { 'socket-type': 'unix', 'socket-name': `${root}/run/${name}` },
			'lease-database': { type: 'memfile', persist: false },
			'client-classes': [ { name: 'old', test: "member('KNOWN')" } ],
			[subnets]: [ {
				id: 1, subnet: either('10.1.0.0/24', 'fd00:1::/64'),
				pools: [ { pool: either('10.1.0.10 - 10.1.0.100', 'fd00:1::10 - fd00:1::100') } ],
				reservations: [ either({ 'hw-address': 'aa:bb:cc:dd:ee:01', 'ip-address': '10.1.0.5' },
					{ duid: '01:02:03:04', 'ip-addresses': [ 'fd00:1::5' ] }) ]
			} ]
		};

		change?.(all, all[subnets][0], all[subnets][0].pools[0], all[subnets][0].reservations[0]);

		return { [part]: all };
	};

	let changes = {
		'a time': all => { all['valid-lifetime'] = 3601; },
		'a fraction': all => { all['t1-percent'] = 0.45; },
		'yes or no': all => { all['store-extended-info'] = true; },
		'a remark': all => { all.comment = 'Upper  Floor'; },
		'a remark on a subnet': (all, subnet) => { subnet['user-context'] = { Room: 'Attic' }; },
		'a logger': all => { all.loggers = [ { name: binary, severity: 'WARN', 'output-options': [ { output: 'syslog' } ] } ]; },
		'a hook': all => { all['hooks-libraries'] = [ { library: HOOK } ]; },
		'an option': all => { all['option-data'] = [ either({ name: 'domain-name-servers', data: '10.0.0.1 ,10.0.0.2' }, { name: 'dns-servers', data: 'FD00:0::1' }) ]; },
		'an option in hex': all => { all['option-data'] = [ { code: either(60, 200), 'csv-format': false, data: 'AB:CD:EF' } ]; },
		'an option in hex, in short': all => { all['option-data'] = [ { code: either(60, 200), 'csv-format': false, data: '1:2:AB' } ]; },
		'an option in quotes': all => { all['option-data'] = [ { code: either(60, 200), 'csv-format': false, data: "'My Data'" } ]; },
		'an option of its own': all => { all['option-def'] = [ { name: 'mine', code: 222, type: 'uint32', space: name } ]; },
		'a class': all => { push(all['client-classes'], { name: 'Guest', test: "substring(option[60].hex,0,3) == 'PXE'" }); },
		'a class only on demand': all => { all['client-classes'][0]['only-if-required'] = true; },
		'the class of a subnet': (all, subnet) => { subnet['client-class'] = 'old'; },
		'the class of a pool': (all, subnet, pool) => { pool['client-class'] = 'old'; },
		'classes on demand': (all, subnet) => { subnet['require-client-classes'] = [ 'old' ]; },
		'a relay': (all, subnet) => { subnet.relay = { 'ip-addresses': [ either('10.9.0.1', 'FD00:9:0::1') ] }; },
		'another range': (all, subnet, pool) => { pool.pool = either('10.1.0.10-10.1.0.120', 'FD00:1::10-fd00:1::200'); },
		'a range that is a block': (all, subnet, pool) => { pool.pool = either('10.1.0.64 - 10.1.0.127', 'fd00:1::100 - fd00:1::1ff'); },
		'a prefix as a range': (all, subnet, pool) => { pool.pool = either('10.1.0.128/25', 'FD00:1:0::1000/120'); },
		'another subnet': all => { push(all[subnets], { id: 2, subnet: either('10.7.0.0/16', 'FD00:7:0::/64') }); },
		'a network': all => { all['shared-networks'] = [ { name: 'Net', [subnets]: [] } ]; },
		'another address': (all, subnet, pool, client) => six ? (client['ip-addresses'] = [ 'FD00:1:0::0006' ]) : (client['ip-address'] = '10.1.0.6'),
		'a name': (all, subnet, pool, client) => { client.hostname = 'Printer'; },
		'another client': (all, subnet, pool, client) => six ? (client.duid = '0A0B0C0D') : (client['hw-address'] = 'AABBCCDDEE02'),
		'a client in hex': (all, subnet, pool, client) => six ? (client.duid = '0x0a0b0c0d') : (client['hw-address'] = '0xAABBCCDDEE02'),
		'a client in short': (all, subnet) => push(subnet.reservations, { 'hw-address': '1:2:3:a:b:c' }),
		'a client as text': (all, subnet) => push(subnet.reservations, { [either('client-id', 'duid')]: "'My PC'" }),
		'a client by a hook': (all, subnet) => push(subnet.reservations, { 'flex-id': "'port 1'" }),
		'a client taken away': (all, subnet) => { subnet.reservations = []; },
		'a range taken away': (all, subnet) => { subnet.pools = []; },
		'a subnet taken away': all => { all[subnets] = []; }
	};

	changes['a timer of a subnet'] = (all, subnet) => { subnet['renew-timer'] = 500; };
	changes['a time of a subnet'] = (all, subnet) => { subnet['valid-lifetime'] = 500; };
	changes['two subnets with the same time'] = (all, subnet) => {
		push(all[subnets], { id: 2, subnet: either('10.7.0.0/16', 'FD00:7:0::/64'), 'renew-timer': 500 });
		subnet['renew-timer'] = 500;
	};
	changes['the ways to tell a client'] = all => { all['host-reservation-identifiers'] = either([ 'flex-id', 'hw-address' ], [ 'flex-id', 'duid' ]); };

	if (six) {
		changes['a delegated prefix'] = (all, subnet) => {
			subnet['pd-pools'] = [ { prefix: 'FD00:2:0::', 'prefix-len': 48, 'delegated-len': 64 } ];
		};
		changes['what a relay may supply'] = all => { all['relay-supplied-options'] = [ '110', '24' ]; };
	}

	fs.writefile(file, sprintf('%J', made()));
	system(`KEA_CONTROL_SOCKET_DIR=${root}/run KEA_PIDFILE_DIR=${root}/run KEA_LOCKFILE_DIR=${root}/run KEA_LOG_FILE_DIR=${root}/run ` +
		`${binary} -c ${file} >${root}/${name}.log 2>&1 & echo $! > ${root}/${name}.pid`);

	let answer = command => runtime.control(ctx, name, command);

	for (let i = 0; i < 50 && answer('version-get').result !== 0; i++)
		sleep(200);

	let load = (content, what) => {
		fs.writefile(file, sprintf('%J', content));
		equal(answer('config-reload').result, 0, what);

		return answer('config-get').arguments;
	};

	test(`${binary} gives back what a change brought in a way that is known`, () => {
		equal(answer('version-get').result, 0, fs.readfile(`${root}/${name}.log`));

		let before = load(made(), 'the first');

		for (let what, change in changes) {
			let runs = load(made(change), what);

			equal(pairing.runs_another(made(), made(change), runs), false, `${what}, read`);
			equal(pairing.runs_another(made(), made(change), before), true, `${what}, not read`);

			// And back
			equal(pairing.runs_another(made(change), made(), load(made(), what)), false, `${what} taken back, read`);
			equal(pairing.runs_another(made(change), made(), runs), true, `${what} taken back, not read`);
		}
	});

	system(`kill $(cat ${root}/${name}.pid)`);
}

rm_rf(root);
done();
