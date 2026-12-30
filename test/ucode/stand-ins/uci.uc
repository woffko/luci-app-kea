'use strict';

// Stands in for the module "uci", which the host does not have: the configuration
// is in "UCI", as { FILE: [ SECTION ] }.
export function cursor() {
	let sections = name => global.UCI?.[name] ?? [];
	let find = (name, section) => filter(sections(name), entry => entry['.name'] == section)[0];

	return {
		foreach: (name, kind, call) => {
			for (let section in sections(name))
				if ((kind == null || section['.type'] == kind) && call({ ...section }) === false)
					break;

			return true;
		},
		get: (name, section, option) => option == null ? find(name, section)?.['.type'] : find(name, section)?.[option],
		get_all: (name, section) => find(name, section),
		set: () => true,
		delete: () => true,
		commit: () => true
	};
};
