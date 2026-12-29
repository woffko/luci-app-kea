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

/*
 * The question of ask() that waits for an answer: a function that ends it with one.
 * LuCI has one dialog, and whoever shows another one or hides it tells nobody.
 */
var open = null;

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
	 * user confirms and to false otherwise, also when another dialog takes the
	 * place of the question or something hides it. "message" is a text or a
	 * list of nodes; "kind" is as above.
	 */
	ask: function(title, message, confirmLabel, kind) {
		return new Promise(function(resolve) {
			var observer;
			var node = E("div", {}, typeof message === "string" ? E("p", {}, [ message ]) : message);
			var end = function(value) {
				if (open === end)
					open = null;

				observer.disconnect();
				resolve(value);
			};
			var answer = function(value) {
				return function() {
					end(value);
					ui.hideModal();
				};
			};
			var dialog;

			/* Its place is taken by the one that comes now. */
			if (open)
				open(false);

			dialog = ui.showModal(title, [
				node,
				E("div", { "class": "right" }, [
					E("button", { "class": "btn", "click": answer(false) }, _("Cancel")),
					" ",
					E("button", { "class": confirmClass(kind), "click": answer(true) }, confirmLabel)
				])
			]);

			open = end;
			observer = new MutationObserver(function() {
				if (!dialog.contains(node) || !document.body.classList.contains("modal-overlay-active"))
					end(false);
			});
			observer.observe(dialog, { childList: true });
			observer.observe(document.body, { attributes: true, attributeFilter: [ "class" ] });
		});
	},

	/* Whether a question waits for its answer: no other dialog is to take its place. */
	isAsking: function() {
		return open !== null;
	},

	/* The lines that differ between two texts, from model.lineDiff() */
	renderChanges: function(lines) {
		return lines.length ?
			E("pre", {
				"class": "kea-changes",
				"style": "max-height: 28rem; overflow: auto; white-space: pre-wrap; tab-size: 2"
			}, lines.map(function(line) {
				return E("div", { "style": DIFF_STYLE[line.op] },
					[ line.op === "@" ? line.text || "…" : line.op + " " + line.text ]);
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
