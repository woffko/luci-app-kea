"use strict";
"require baseclass";
"require rpc";
"require ui";

/*
 * The note at the top of the page that a change of Kea is saved and not in
 * force yet. Every page of LuCI loads this file, so what the dialog needs is
 * loaded when somebody opens it.
 */

var callWaiting = rpc.declare({
	object: "luci.kea",
	method: "getWaiting",
	expect: { waiting: [] }
});

return baseclass.extend({
	/* Ask what waits, and show it. Resolves to the list. */
	refresh: function() {
		var self = this;

		/* Nobody is logged in: this is the login page. */
		if (!L.env.sessionid)
			return Promise.resolve([]);

		return L.resolveDefault(callWaiting(), []).then(function(waiting) {
			waiting = Array.isArray(waiting) ? waiting : [];

			if (waiting.length)
				ui.showIndicator("kea-changes", _("Unsaved Changes") + ": Kea", function() {
					return self.open();
				});
			else
				ui.hideIndicator("kea-changes");

			return waiting;
		});
	},

	open: function() {
		return L.require("kea.waiting").then(function(waiting) {
			return waiting.open();
		});
	}
});
