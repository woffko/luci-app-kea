// SPDX-License-Identifier: Apache-2.0

'use strict';

// The size of an answer. ubus takes 1 MB in one message. rpcd ends when an answer is
// larger, and with it every session of LuCI.

const LIMIT = 1000 * 1024;

const padded = size => (size + 3) & ~3;

// How many bytes a value takes in a message, with the length of its name: rpcd makes a
// "blobmsg" of it, where all of them begin at a multiple of four.
export function size(value, name) {
	let kind = type(value);
	let bytes = 4 + padded(3 + (name ?? 0));

	if (kind == 'object')
		for (let key, member in value)
			bytes += size(member, length(key));
	else if (kind == 'array')
		for (let item in value)
			bytes += size(item);
	else if (kind == 'string')
		bytes += padded(length(value) + 1);
	else if (value != null)
		bytes += kind == 'bool' ? 4 : 8;

	return bytes;
};

// Every string in a value as "told" gives it, in place. The names of members stay.
function retell(value, told) {
	if (!(type(value) in [ 'object', 'array' ]))
		return;

	for (let name, member in value) {
		if (type(member) != 'string') {
			retell(member, told);
			continue;
		}

		let instead = told(member);

		if (instead != member)
			value[name] = instead;
	}
}

// The methods of a plugin of rpcd, each with a look at its answer. One that is too large is
// not sent: the caller gets the error "no data" of ubus, as if none had come. This
// is the last resort. What can be long is cut before, and the page told so.
//
// "told" makes of a string what a user may see of it who may only read. The answers of
// the methods in "readers" have it done to all of their strings.
export function limited(methods, readers, told) {
	for (let name, method in methods) {
		let call = method.call;
		let masked = name in (readers ?? []);

		method.call = request => {
			let reply = call(request);

			if (masked)
				retell(reply, told);

			return size(reply) > LIMIT ? null : reply;
		};
	}

	return methods;
};
