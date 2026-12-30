// SPDX-License-Identifier: Apache-2.0

'use strict';

// Regular expressions that mean the same with every ucode. With the one of OpenWrt
// 25.12.7 "^" and "$" match at each line of a text, and neither "." nor "[^x]" takes a
// line break. With the one of 25.12.6 it is the other way round, and the flag /s turns
// it around in both. A search also ends at the first NUL byte, and does not see what
// stands behind it.
//
// So an expression with one of these is not used on a text as it comes. It gets a text
// of one line, by one of the functions here.

// What takes the place of a NUL byte: as long, and no blank
export const NUL = '\x01';

export function without_nul(text) {
	return join(NUL, split(`${text ?? ''}`, '\0'));
};

// The text with a blank for each line break, and as long as before
export function one_line(text) {
	return join(' ', split(without_nul(text), '\n'));
};

// The match of a value, or null, also when it has a line break or a NUL byte in it
export function match_line(value, expression) {
	let text = `${value ?? ''}`;

	return index(text, '\n') < 0 && index(text, '\0') < 0 ? match(text, expression) : null;
};

// The match of an expression with "^" at the start of a text, and not at that of a
// later line. This is for one without "$", which would find the end of a line.
export function match_start(text, expression) {
	let found = match(text, expression);

	return found && index(text, found[0]) == 0 ? found : null;
};
