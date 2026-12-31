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

/*
 * The error of a call that this user may not do; LuCI has the code only in the
 * text. It is -32002 of the web server of LuCI, and "permission denied" of ubus
 * with luci-rs.
 */
function isDenied(err) {
	return /-32002|ubus code 6\b/.test((err && err.message) || err);
}

/* The place in the header where the themes of LuCI show such notes. */
function headerPlace() {
	return document.querySelector("#indicators");
}

function isKeaPage() {
	return (L.env.requestpath || []).slice(0, 3).join("/") === "admin/services/kea";
}

function showNote(open) {
	var label = _("Unsaved Changes") + ": Kea";
	var view = document.querySelector("#view");

	if (headerPlace())
		ui.showIndicator("kea-changes", label, open);
	else if (view && isKeaPage() && !document.querySelector("#kea-note"))
		view.parentNode.insertBefore(E("p", { "id": "kea-note" }, [
			E("button", { "class": "btn cbi-button cbi-button-action", "click": open }, [ label ])
		]), view);
}

function hideNote() {
	var note = document.querySelector("#kea-note");

	ui.hideIndicator("kea-changes");

	if (note)
		note.remove();
}

return baseclass.extend({
	isDenied: isDenied,

	/*
	 * Whether this page can show the note. The pages of luci-rs have no header of
	 * LuCI: each runs in a frame, and a call that its own application has not
	 * declared is reported to the user as blocked. So those of Kea have the note
	 * above their content there, and the others neither have it nor ask.
	 */
	canShow: function() {
		return headerPlace() != null || isKeaPage();
	},

	/* Ask what waits, and show it. Resolves to the list, and fails when the call does. */
	ask: function() {
		var self = this;

		return callWaiting().then(function(waiting) {
			if (waiting.length)
				showNote(function() {
					return self.open();
				});
			else
				hideNote();

			return waiting;
		});
	},

	/*
	 * The same, but with null when no answer came: what was shown before stays
	 * then. A refusal is none either: luci-rs refuses what is new in the access
	 * list until it is started again.
	 */
	refresh: function() {
		/* Nobody is logged in: this is the login page. */
		if (!L.env.sessionid)
			return Promise.resolve([]);

		return this.ask().catch(function() {
			return null;
		});
	},

	open: function() {
		return L.require("kea.waiting").then(function(waiting) {
			return waiting.open();
		});
	}
});
