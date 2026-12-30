/*
 * Minimal loader for LuCI JavaScript modules, for unit tests under Node.
 *
 * A LuCI module is a script that names its dependencies in "require"
 * directives and returns a class. LuCI wraps the source in a function whose
 * parameters are the required modules and instantiates the returned class.
 * This loader does the same for modules that only need "baseclass", and with
 * stand-ins for what the others need.
 */
"use strict";

const fs = require("fs");
const path = require("path");

const RESOURCES = path.join(__dirname, "..", "..", "luci-app-kea", "htdocs", "luci-static", "resources");

const baseclass = {
	extend(properties) {
		function Module() {}
		Module.prototype = properties;
		return Module;
	}
};

function loadModule(name) {
	const file = path.join(RESOURCES, name.replace(/\./g, "/") + ".js");
	const source = fs.readFileSync(file, "utf8");
	const required = [];

	source.replace(/^\s*["']require ([^"' ]+)(?: as ([A-Za-z_]\w*))?["'];?\s*$/gm,
		(match, module, alias) => required.push(alias || module));

	const unsupported = required.filter((module) => module !== "baseclass");

	if (unsupported.length)
		throw new Error(name + " requires unsupported modules: " + unsupported.join(", "));

	/* "_" is the LuCI translation function; tests use the source strings. */
	const factory = new Function("baseclass", "_", source);
	const Module = factory(baseclass, (string) => string);

	return new Module();
}

/* String.format() of LuCI, as far as the pages use it */
function translate(string) {
	return Object.assign(new String(string), {
		format: (...args) => string.replace(/%[sd]/g, () => String(args.shift()))
	});
}

function element(tag, attributes, children) {
	const bare = Array.isArray(attributes) || typeof attributes !== "object" || attributes === null || "children" in attributes;

	return { tag, children: bare ? attributes : children };
}

/*
 * The same with "env" for the modules by their aliases, and for the objects of
 * the browser and of LuCI. A view is returned as LuCI makes it, too.
 */
function loadPage(name, env) {
	const source = fs.readFileSync(path.join(RESOURCES, name.replace(/\./g, "/") + ".js"), "utf8");
	const scope = { baseclass, view: baseclass, _: translate, E: element, ...env };

	source.replace(/^\s*["']require ([^"' ]+)(?: as ([A-Za-z_]\w*))?["'];?\s*$/gm, (match, module, alias) => {
		const short = alias || module;

		/* The real ones need nothing of LuCI. */
		if (!(short in scope) && /^kea\.(model|ha|pair|children)$/.test(module))
			scope[short] = loadModule(module);

		if (!(short in scope))
			throw new Error(name + " requires a module without a stand-in: " + module);
	});

	const Module = new Function(...Object.keys(scope), source)(...Object.values(scope));

	return new Module();
}

module.exports = { loadModule, loadPage };
