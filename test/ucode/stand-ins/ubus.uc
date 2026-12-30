'use strict';

// Stands in for the module "ubus", which the host does not have: nobody answers.
export function connect() {
	return { call: () => null };
};
