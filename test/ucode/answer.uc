'use strict';

import { test, equal, ok, done } from './lib.uc';
import { size, limited } from 'luci.kea.answer';

test('the size of an answer is that of the message ubus makes of it', () => {
	// As libubox writes it: a head of 4 bytes, the length and the text of the name with a
	// zero byte, the value, and each of them padded to a multiple of 4
	equal(size({}), 8);
	equal([ size('', 0), size('abc', 1), size('abcd', 2), size(null, 1), size(true, 1) ], [ 12, 12, 20, 8, 12 ]);
	equal(size({ a: [ 'x', 'y' ], b: { c: 'z' } }), 8 + (8 + 12 + 12) + (8 + 12));

	// A number has 4 bytes there, or 8. The more counts.
	equal(size(1, 1), 16);
});

test('an answer that is larger than ubus takes is not sent', () => {
	let text = sprintf('%1000s', '');
	let long = n => map(split(sprintf('%' + n + 's', ''), ''), () => text);
	let asked = [];
	let methods = limited({
		small: { args: { a: 1 }, call: request => ({ sum: request.args.a + 1 }) },
		large: { call: request => { push(asked, request); return { long: long(request.n) }; } },
		none: { call: () => null }
	});

	equal([ methods.small.args, methods.small.call({ args: { a: 2 } }), methods.none.call({}) ], [ { a: 1 }, { sum: 3 }, null ]);
	equal(length(methods.large.call({ n: 1000 }).long), 1000);
	equal(methods.large.call({ n: 1050 }), null);
	equal(length(asked), 2);
});

test('every string of an answer to a reader is told as it may be seen, and nothing else is', () => {
	let answer = () => ({ a: 'x', b: [ 'x', 7, null, { x: 'x', c: true } ], d: { e: [ [ 'y' ] ] } });
	let methods = limited({ reads: { call: answer }, writes: { call: answer }, none: { call: () => null } },
		[ 'reads', 'none' ], text => text == 'x' ? 'xx' : text);

	equal(methods.reads.call({}), { a: 'xx', b: [ 'xx', 7, null, { x: 'xx', c: true } ], d: { e: [ [ 'y' ] ] } });
	equal(methods.writes.call({}), answer());
	equal(methods.none.call({}), null);

	// It is measured as it is sent.
	let text = sprintf('%1000s', '');
	let much = () => map(split(sprintf('%600s', ''), ''), () => text);

	methods = limited({ reads: { call: much }, writes: { call: much } }, [ 'reads' ], text => text + text);
	equal([ methods.reads.call({}), length(methods.writes.call({})) ], [ null, 600 ]);
});

done();
