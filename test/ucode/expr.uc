'use strict';

// Expressions that mean the same with every ucode. Run with that of OpenWrt 25.12.6
// and of 25.12.7: "^" and "$" are the ends of a line in one of them.

import { test, equal, done } from './lib.uc';
import { NUL, match_line, match_start, one_line, without_nul } from 'luci.kea.expr';
import * as config from 'luci.kea.config';
import * as importer from 'luci.kea.importer';
import * as net from 'luci.kea.net';
import * as pair from 'luci.kea.pair';
import * as pairing from 'luci.kea.pairing';

test('a value of more than one line matches nothing', () => {
	equal(match_line('24', /^[0-9]+$/), [ '24' ]);
	equal(match_line(24, /^[0-9]+$/), [ '24' ]);
	equal(match_line('a\tb', /^(.)[^x](.)$/), [ 'a\tb', 'a', 'b' ]);

	for (let value in [ '24\n', '\n24', 'x\n24', '24\nx', '24\0', '24\0x', '', null ])
		equal(match_line(value, /^[0-9]+$/), null, sprintf('%J', value));
});

test('the start is that of the text and not that of a line', () => {
	equal(match_start('ab\ncd', /^[a-z]+/), [ 'ab' ]);
	equal(match_start('1\nab', /^[a-z]+/), null);
	equal(match_start('\nab', /^[a-z]+/), null);
	equal(match_start('1\nab', /^[a-z]*/), [ '' ]);
	equal(match_start('', /^[a-z]+/), null);
	equal(match_start(null, /^[a-z]+/), null);
});

test('a text keeps its length without its line breaks', () => {
	equal(one_line('a\n\0\nb'), `a ${NUL} b`);
	equal(without_nul('a\n\0b\0'), `a\n${NUL}b${NUL}`);
	equal([ one_line(null), without_nul(null), one_line(5) ], [ '', '', '5' ]);
});

// What looks right in one of its lines is no good value.
test('no check of the application takes a value of two lines', () => {
	for (let tail in [ '\nx', '\n24', '\n' ]) {
		equal(config.valid_backup_id('20260101T000000Z' + tail), false);
		equal(config.valid_backup_id('x\n20260101T000000Z'), false);
		equal(net.ipv4_to_int('192.0.2.1' + tail), null);
		equal(net.parse_cidr('192.0.2.0/24' + tail), null);
	}

	equal(net.netmask_to_prefix('255.255.255.0\n'), null);
	equal(net.parse_cidr6('2001:db8::/64\n'), null);
	equal(net.token_address('2001:db8::/64', '1\n2'), null);
	equal(importer.parse_duid('0001\n0002'), importer.parse_duid('no'));
	equal(importer.valid_hostname('a\nb'), false);
	equal(pair.edited_at({ version: 'x\n5-t0000000a', time: 7 }), 7);
	equal(pair.edited_at({ version: '5-t0000000a', time: 7 }), 10);
	equal(pairing.plain_members({ data: "'a\nb'" }, '', {}), { '\ndata=610a62': 1 });
});

done();
