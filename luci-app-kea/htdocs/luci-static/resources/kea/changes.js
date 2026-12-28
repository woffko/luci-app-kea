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
	expect: { waiting: [] },
	reject: true
});

/* The error of a call that this user may not do; LuCI has the code only in the text. */
function isDenied(err) {
	return /-32002/.test((err && err.message) || err);
}

return baseclass.extend({
	isDenied: isDenied,

	/*
	 * Ask what waits, and show it. Resolves to the list, or to null when no
	 * answer came: what was shown before stays then.
	 */
	refresh: function() {
		var self = this;

		/* Nobody is logged in: this is the login page. */
		if (!L.env.sessionid)
			return Promise.resolve([]);

		return callWaiting().catch(function(err) {
			return isDenied(err) ? [] : null;
		}).then(function(waiting) {
			if (!waiting)
				return null;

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
