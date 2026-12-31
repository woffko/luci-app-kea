"use strict";
"require baseclass";
"require kea.changes as changes";

/*
 * LuCI loads what is in this directory on each of its pages, whichever it is.
 * Changes of Kea that wait are to be seen everywhere, as those of LuCI are.
 */
return baseclass.extend({
	__init__: function() {
		if (changes.canShow())
			changes.refresh();
	}
});
