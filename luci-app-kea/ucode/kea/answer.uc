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

// The methods of a plugin of rpcd, each with a look at its answer. One that is too large is
// not sent: the caller gets the error "no data" of ubus, as if none had come. This
// is the last resort. What can be long is cut before, and the page told so.
export function limited(methods) {
	for (let name, method in methods) {
		let call = method.call;

		method.call = request => {
			let reply = call(request);

			return size(reply) > LIMIT ? null : reply;
		};
	}

	return methods;
};
