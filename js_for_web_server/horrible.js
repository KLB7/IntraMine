// horrible.js: horribleEscape() and horribleUnescape().
// Mainly for use with "tool tips" displayed by tooltip.js#showhint().
// There, hintContents comes from <a onmouseover=showhint(hintContents)..., and has <table>, <div>
// etc elements that won't display properly as-is. So they are "de-natured" or "escaped" in
// gloss.pm#Gloss() at the end with a call to horribleEscape(), replacing eg " with__DQUOTE_REP__
// and restored in tooltip.js#showhint()  by doing the opposite (horribleUnescape())
// just before display.


// Interim hack, replace troublesome characters (in description)
// with placeholders. These are undone when presenting description for
// editing, and also in gloss.pm#Gloss() when applying Gloss to the
// description.
function horribleEscape(text) {
	text = text.replace(/\=/g, 'XEQRX');
	text = text.replace(/\"/g, 'XDQRX');
	text = text.replace(/\'/g, 'XSQRX');
	text = text.replace(/\+/g, 'XPSRX');
	text = text.replace(/\%/g, 'XPCRX');
	text = text.replace(/\&/g, 'XAMRX');
	text = text.replace(/\\t/g, 'XTRX');
	text = text.replace(/\\/g, 'XBSRX');

	return(text);        
}

// Reverse of horribleEscape just above.
function horribleUnescape(text) {
	text = text.replace(/XEQRX/g, '=');
	text = text.replace(/XDQRX/g, '\"');
	text = text.replace(/XSQRX/g, '\'');
	text = text.replace(/XPSRX/g, '+');
	text = text.replace(/XPCRX/g, '%');
	text = text.replace(/XAMRX/g, '&');
	text = text.replace(/XTRX/g, '\\t');
	text = text.replace(/XBSRX/g, '\\');

	return(text);
}

function horribleUnescapeOldAndNew(text) {
	text = text.replace(/XXEQUALSIGN_REPXX/g, '=');
	text = text.replace(/XXDQUOTE_REPXX/g, '\"');
	text = text.replace(/XXONEQUOTE_REPXX/g, '\'');
	text = text.replace(/XXPLUSSIGN_REPXX/g, '+');
	text = text.replace(/XXPERCENTSIGN_REPXX/g, '%');
	text = text.replace(/XXAMPERSANDSIGN_REPXX/g, '&');
	text = text.replace(/XXTABERINOXX/g, '\\t');
	text = text.replace(/XXBSINOXX/g, '\\');

	text = text.replace(/XEQRX/g, '=');
	text = text.replace(/XDQRX/g, '\"');
	text = text.replace(/XSQRX/g, '\'');
	text = text.replace(/XPSRX/g, '+');
	text = text.replace(/XPCRX/g, '%');
	text = text.replace(/XAMRX/g, '&');
	text = text.replace(/XTRX/g, '\\t');
	text = text.replace(/XBSRX/g, '\\');
	
	text = text.replace(/__EQUALSIGN_REP__/g, '=');
	text = text.replace(/__DQUOTE_REP__/g, '\"');
	text = text.replace(/__ONEQUOTE_REP__/g, '\'');
	text = text.replace(/__PLUSSIGN_REP__/g, '+');
	text = text.replace(/__PERCENTSIGN_REP__/g, '%');
	text = text.replace(/__AMPERSANDSIGN_REP__/g, '&');
	text = text.replace(/__TABERINO__/g, '\\t');
	text = text.replace(/__BSINO__/g, '\\');

	text = text.replace(/_EQR_/g, '=');
	text = text.replace(/_DQR_/g, '\"');
	text = text.replace(/_SQR_/g, '\'');
	text = text.replace(/_PSR_/g, '+');
	text = text.replace(/_PCR_/g, '%');
	text = text.replace(/_AMR_/g, '&');
	text = text.replace(/_TR_/g, '\\t');
	text = text.replace(/_BSR_/g, '\\');

	return(text);
}

function putRealQuotes(text) {
	text = text.replace(/\&quot;/g, '\"');

	return(text);
}