"use strict";
"require baseclass";
"require ui";

/*
 * Dialogs shared by the Kea pages: a confirmation, a question, and a view
 * of what a save would change.
 */

var DIFF_STYLE = {
	"-": "background: #f8e8e8; color: #7a1f1f",
	"+": "background: #e8f6e8; color: #1f7a1f",
	"@": "color: #888",
	" ": ""
};

function confirmClass(kind) {
	return "btn " + (kind === "positive" ? "cbi-button-positive" : "cbi-button-negative") + " important";
}

return baseclass.extend({
	/* Ask before doing something; "kind" styles the confirming button. */
	confirm: function(title, message, confirmLabel, action, kind) {
		ui.showModal(title, [
			E("p", {}, typeof message === "string" ? [ message ] : message),
			E("div", { "class": "right" }, [
				E("button", { "class": "btn", "click": ui.hideModal }, _("Cancel")),
				" ",
				E("button", {
					"class": confirmClass(kind),
					"click": function() {
						ui.hideModal();

						return action();
					}
				}, confirmLabel)
			])
		]);
	},

	/*
	 * Ask a question that the caller waits for: resolves to true when the
	 * user confirms and to false otherwise. "message" is a text or a list
	 * of nodes; "kind" is as above.
	 */
	ask: function(title, message, confirmLabel, kind) {
		return new Promise(function(resolve) {
			var answer = function(value) {
				return function() {
					ui.hideModal();
					resolve(value);
				};
			};

			ui.showModal(title, [
				E("div", {}, typeof message === "string" ? E("p", {}, [ message ]) : message),
				E("div", { "class": "right" }, [
					E("button", { "class": "btn", "click": answer(false) }, _("Cancel")),
					" ",
					E("button", { "class": confirmClass(kind), "click": answer(true) }, confirmLabel)
				])
			]);
		});
	},

	/* The lines that differ between two texts, from model.lineDiff() */
	renderChanges: function(lines) {
		return lines.length ?
			E("pre", {
				"class": "kea-changes",
				"style": "max-height: 28rem; overflow: auto; white-space: pre-wrap; tab-size: 2"
			}, lines.map(function(line) {
				return E("div", { "style": DIFF_STYLE[line.op] },
					[ line.op === "@" ? "…" : line.op + " " + line.text ]);
			})) :
			E("p", { "class": "kea-changes" }, _("There are no changes."));
	},

	/*
	 * Show the lines a save would change. "lines" is the result of
	 * model.lineDiff(); "note" is an optional remark shown above them.
	 */
	showChanges: function(lines, note) {
		ui.showModal(_("Changes"), [
			note ? E("p", {}, [ note ]) : "",
			this.renderChanges(lines),
			E("div", { "class": "right" }, [
				E("button", { "class": "btn", "click": ui.hideModal }, _("Close"))
			])
		]);
	}
});
