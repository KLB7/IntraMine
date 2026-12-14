// viewerStart.js: used for non-CodeMirror views in intramine_viewer.pl.
// Manage layout changes on resize, jump to an anchor
// Put highlight hits in text and on scrollbar.
// Show/hide any initial search hits provided in highlightitems.
// Preserve user selection when marking, by remembering selection range, removing selected
// text before marking, then restoring text and selection range after marking (patent not pending).

const delay = ms => new Promise(res => setTimeout(res, ms));

// An id (incremented) for Mermaid diagrams.
let mermInt = 1;

let markerMainElement = document.getElementById(cmTextHolderName);
if (markerMainElement === null)
	{
	markerMainElement = document.getElementById("scrollText");
	}
if (markerMainElement === null)
	{
	markerMainElement = document.getElementById(specialTextHolderName);
	}

let tocMainElement = document.getElementById("scrollContentsList");

let onMobile = false; // Set below, true if we have touch events.
if (typeof window.ontouchstart !== 'undefined')
	{
	onMobile = true;
	}

let diffScrollMarkerClass = "diff-scroll"; // For markDiffsInScrollbar()

window.addEventListener("load", function() {reJumpAndHighlight(false);});
window.addEventListener("resize", JD.debounce(doResize, 100));

// Hide messy redraw. See also showMainContent called in finishStartup() below.
hideMainContent();

// Adjust some element heights so scrolling works properly.
function doResize(reloading = false) {
	restoreColumnWidths();

	let rule = document.getElementById("rule_above_editor");
	let pos = getPosition(rule);
	let rect = rule.getBoundingClientRect();
	let ruleHeight = rect.height;

	let windowHeight = window.innerHeight;
	let elHeight = windowHeight - pos.y - ruleHeight - 8;
	let newHeightPC = (elHeight / windowHeight) * 100;
	let el = document.getElementById("scrollAdjustedHeight");
	el.style.height = newHeightPC + "%";

	if (tocMainElement !== null)
		{
		let tocMarginTop =
				parseInt(window.getComputedStyle(tocMainElement).getPropertyValue('margin-top'));
		let tocHeight = elHeight - tocMarginTop;
		if (onMobile)
			{
			tocHeight -= 20;
			}
		else
			{
			tocHeight -= 16;
			}
		let newTocHeightPC = (tocHeight / elHeight) * 100;
		tocMainElement.style.height = newTocHeightPC + "%";
		}

	if (!reloading && initialSearchHitsAreShowing)
		{
		removeInitialHighlights();
		highlightInitialItems();
		}

	markDiffsInScrollbar(diffScrollMarkerClass);

	if (!onMobile)
		{
		scrollIndicator();
		}
	else
		{
		scrollMobileIndicator(); // if mobile
		}
	
	reJump();
	
	updateToggleBigMoveLimit();

	repositionTocToggle();
}

// On "load", scroll any location.hash position into view, and put highlights on any
// words that formed part of a search that produced this file as a hit.
// See intramine_viewer.pl#InitialHighlightItems().
async function reJumpAndHighlight(reloading=false) {
	addDragger && addDragger(reloading); // dragTOC.js#addDragger()
	
	reJump(100); // "100" adds a slight delay before line number scrollIntoView().
	updateToggleBigMoveLimit();
	updateTogglePositions();
	if (!reloading)
		{
		highlightInitialItems();
		}

	setIsMarkdown();

	await delay(150);

	if (reloading)
		{
		forgetLinesSeen();
		}

	if (isMarkdown)
		{
		addAutoLinksForMarkdown();
		}
	else
		{
		addAutoLinks();
		maintainShowHideDiffs();
		}
}

// Set top of nav to zero, fixes an iPad scroll problem where nav goes off the top.
function resetTopNavPosition() {
	let nav = document.getElementById("nav"); // nope nav.style.top = 0;
	if (nav !== null)
		{
		nav.parentNode.scrollTop = 0;
		}
}

// Scroll element into view, based on ID named in location.hash.
function reJump(delayMsec) {
	// Markdown is special since it has no line numbers.
	// We look at localStorage for a line number, if found
	// attempt to count through the elements in the contents
	// and jump. False if no jump.
	if (markdownJump())
		{
		return;
		}
	
	if (delayMsec === undefined)
		{
		delayMsec = 0;
		}

	let useStorage = false;

	let h = location.hash;

	if (h.length <= 1)
		{
		let lineNumberStr = sessionStorage.getItem('lineNumberStr');
		if (lineNumberStr !== null && lineNumberStr !== "")
			{
			setTimeout(function() {
				clearSessionLineNumber();
				}, 4000);
			}
		if (lineNumberStr !== null && lineNumberStr !== "" && !isNaN(lineNumberStr))
			{
			// Skip storage if we are coming from the Search page.
			if (location.href.indexOf("searchItems=") < 0)
				{
				useStorage = true;
				}
			}
		}


	if (!useStorage && h.length > 1)
		{
		// strip leading '#'
		h = h.replace(/^#/, '');
		h = decodeURIComponent(h);
		// TEST ONLY
		//console.log("Before: |" + h + "|");
		h = slugifyHeading(h);
		// TEST ONLY
		//console.log(" AFTER: |" + h + "|");
		if (h.indexOf('"') == 0)
			{
			h = h.substring(1);
			h = h.substring(0, h.length - 1);
			}

		if (isNaN(h))
			{
			let el = getElementForHash(h);
			if (el === null)
				{
				let simplerHCopy = h.toLowerCase();
				simplerHCopy = simplerHCopy.replace(/\W/g, '_');

				el = document.getElementById(simplerHCopy);
				}		
			
			if (el !== null)
				{
				el.scrollIntoView();
				resetTopNavPosition();
				if (!onMobile)
					{
					scrollIndicator();
					}
				else
					{
					scrollMobileIndicator(); // if mobile
					}
				}
			// TEST ONLY
			else
				{
				//console.log("el is null. h is |" + h + "|");
				}
			}
		else
			{
			reJumpToLineNumber(h, delayMsec);
			}
		}
	else if (useStorage)
		{
		let lineNumberStr = sessionStorage.getItem('lineNumberStr');
		if (lineNumberStr !== null && lineNumberStr !== "")
			{
			if (!isNaN(lineNumberStr))
				{
				reJumpToLineNumber(lineNumberStr, delayMsec);
				}
			}
		}
}

/**
 * Converts a heading string into a clean, URL-safe slug.
 * @param {string} headingText - The raw text to slugify.
 * @returns {string} The cleaned, hyphenated slug.
 */
function slugifyHeading(headingText) {
    if (!headingText) return "";

    // 1. Strip out markdown inline elements first (bold, italics, code blocks)
    let cleanText = headingText;
    cleanText = cleanText.replace(/\*\*|__/g, "");  // Strip bold syntax
    cleanText = cleanText.replace(/\*|_/g, "");     // Strip italic syntax
    cleanText = cleanText.replace(/`/g, "");        // Strip inline backtick code syntax
    cleanText = cleanText.replace(/<[^>]*>/g, "");  // Strip inline HTML tags (like <kbd>)

    // 2. Convert to lowercase
    cleanText = cleanText.toLowerCase();

    // 3. Strip all characters that are NOT letters, numbers, spaces, hyphens, or underscores
    // The 'u' flag enables Unicode property escapes (\p) for global language support
    cleanText = cleanText.replace(/[^\p{L}\p{M}\p{N}\s\-_]/gu, "");

    // 4. Replace spaces with single hyphens
    cleanText = cleanText.replace(/\s+/g, "-");

    return cleanText;
}

function clearSessionLineNumber() {
	sessionStorage.setItem('lineNumberStr', "");
	let lineNumberStr = sessionStorage.getItem('lineNumberStr');
	if (lineNumberStr === null && lineNumberStr !== "")
		{
		lineNumberStr = "NULL";
		}
}

// FIRST check location.hash
// Retrieve line number to scroll to from localStorage.
// Count up through the elements in the HTML until line number is reached,
// scroll to that element.
// Each P, H1..H6, HR counts as two lines.
//
function markdownJump() {
	// We're (probably) going to a header if location.hash is set
	// if so, return true.
	// let h = location.hash;
	// if (h.length > 1)
	// 	{
	// 	return(true);
	// 	}
	let markdownLineNumberKey = thePath + '?' + "markdownline";
	let markdownLineNumberStr = localStorage.getItem(markdownLineNumberKey);
	if (markdownLineNumberStr === null || markdownLineNumberStr === "")
		{
		return(false);
		}
	let markdownLineNumber = Number(markdownLineNumberStr);
	++markdownLineNumber;

	// Note sure why I was deleting the remembered line number,
	// leaving it in for now.
	//localStorage.removeItem(markdownLineNumberKey);

	const textDiv = document.getElementById("scrollTextRightOfContents");
	if (textDiv === null)
		{
		return(false);
		}
	if (typeof(textDiv.children) === 'undefined')
		{
		return(false);
		}
	
	const kids = textDiv.children;
	if (kids.length === 0)
		{
		return(false);
		}

	let preHeight = preLineHeight();
	let el = null; // the goal element
	let lineNumber = 1;
	let done = false;
	let isSubElement = false;
	let textDivOffset = textDiv.offsetTop;
	let parentElementOffset = 0;
	let elementOffset = 0;
	for (let i = 0; i < kids.length; ++i)
		{
		let kidsName = kids[i].nodeName;

		if ( kidsName === 'P' || kidsName === 'DIV' || kidsName === 'H1'
				|| kidsName === 'H2' || kidsName === 'H3' || kidsName === 'H4'
				|| kidsName === 'H5' || kidsName === 'H6' || kidsName === 'HR'
				|| kidsName === 'CODE' )
			{
			++lineNumber;
			++lineNumber; // sic, HTML puts in a blank line with margin on bottom
			if (lineNumber >= markdownLineNumber)
				{
				el = kids[i];
				break;
				}

			const paraKids = kids[i].children;
			for (let j = 0; j < paraKids.length; ++j)
				{
				let paraKidsName = paraKids[j].nodeName;
				if (paraKidsName === 'IMG')
					{
					++lineNumber;
					if (lineNumber >= markdownLineNumber)
						{
						el = kids[i];
						done = true;
						break;
						}		
					}
				}
			}
		else if (kidsName === 'TABLE')
			{
			const rows = kids[i].rows;
			if (rows.length === 0)
				{
				continue;
				}
			for (let j = 0; j < rows.length; ++j)
				{
				++lineNumber;
				if (j === 0)
					{
					++lineNumber; // for the | :---- row at top of table
					}
				if (lineNumber >= markdownLineNumber)
					{
					if (j > 1)
						{
						el = rows[j-1];
						}
					else
						{
						el = rows[j];
						}
					isSubElement = true;
					parentElementOffset = kids[i].offsetTop - textDivOffset;
					elementOffset = rows[j].offsetTop;
					//el = kids[i];
					done = true;
					break;
					}
				}
			}
		else if (kidsName === 'UL' || kidsName === 'OL')
			{
			const listItems = kids[i].children;
			if (listItems.length === 0)
				{
				continue;
				}

			//++lineNumber;
			
			for (let j = 0; j < listItems.length; ++j)
				{
				++lineNumber;
				if (lineNumber >= markdownLineNumber)
					{
					el = listItems[j];
					isSubElement = true;
					parentElementOffset = kids[i].offsetTop - textDivOffset;
					elementOffset = j * el.offsetHeight; // odd hack, but it works
					//el = kids[i];
					done = true;
					break;
					}
				else
					{
					let subkids = listItems[j].children;
					for (let k = 0; k < subkids.length; ++k)
						{
						let subkidsName = subkids[k].nodeName;
						if (subkidsName === 'UL' || subkidsName === 'OL')
							{
							const sublistItems = subkids[k].children;
							for (let n = 0; n < sublistItems.length; ++n)
								{
								++lineNumber;
								if (lineNumber >= markdownLineNumber)
									{
									el = listItems[j];
									isSubElement = true;
									parentElementOffset = kids[i].offsetTop - textDivOffset;				
									elementOffset = j * el.offsetHeight; // odd hack, but it works
									//el = kids[i];
									done = true;
									break;
									}
								}
							}
						}
					}
				if (done)
					{
					break;
					}
				}
			}
		else if (kidsName === 'PRE')
			{
			let preLength = kids[i].textContent.split('\n').length;
			lineNumber += preLength;
			if (lineNumber >= markdownLineNumber)
				{
				el = kids[i];
				// Another hack
				isSubElement = true;
				parentElementOffset = kids[i].offsetTop - textDivOffset;
				let lineDiff = lineNumber - markdownLineNumber;
				elementOffset = -lineDiff * preHeight; // scroll back from bottom
				done = true;
				break;
				}
			}
		else
			{
			console.log("UNHANDLED: " + kidsName + "ca line " + lineNumber);
			++lineNumber;
			}
		
		if (done)
			{
			break;
			}
		} // for (let i = 0; i < kids.length; ++i)

	let result = false;

	if (el === null && kids.length > 0)
		{
		el = kids[kids.length - 1];
		}
	
	if (el !== null)
		{
		if (isSubElement)
			{
			textDiv.scrollTo({
				top: parentElementOffset + elementOffset
				});
			}
		else
			{
			el.scrollIntoView();
			}
		
		resetTopNavPosition();
		if (!onMobile)
			{
			scrollIndicator();
			}
		else
			{
			scrollMobileIndicator(); // if mobile
			}
		result = true;
		}

	return(result);
}

function preLineHeight() {
	const preElement = document.querySelector('pre');
	if (preElement === null)
		{
		return(17);
		}
	const computedStyle = window.getComputedStyle(preElement);
	const lineHeight = computedStyle.lineHeight;

	let lineHeightInPixels;
	if (lineHeight.endsWith('px')) {
		lineHeightInPixels = parseFloat(lineHeight);
	} else if (lineHeight === 'normal') {
		// If line-height is "normal", you'll need to estimate based on the font-size
		const fontSize = parseFloat(computedStyle.fontSize);
		lineHeightInPixels = fontSize * 1.2; // common default for "normal" line-height
	} else {
		// For other units like 'em', you'll need to convert to pixels
		const fontSize = parseFloat(computedStyle.fontSize);
		if (lineHeight.endsWith('em')) {
			lineHeightInPixels = parseFloat(lineHeight) * fontSize;
		} else {
			// handle other units as needed
			lineHeightInPixels = 17; // Set to null or handle appropriately
		}
	}

	return (lineHeightInPixels);
}

// Progressively shorten 'h' word by word as necessary until an anchor id is found. If the
// remaining part of 'h' is a number, though, jump to that line. If an anchor id is found,
// return the corresponding element in the html text.
//
// This "shortening" approach is needed because 'h' may be too long, if it was part of a link
// in a text file where the link was not quoted: when making the link, we didn't know where
// the hash stopped, and just grabbed a hundred or so characters after the '#'.
// [See intramine_file_viewer_cm.pl#RememberTextOrImageFileMention().]
function getElementForHash(h) {
	let hCopy = h;
	hCopy = hCopy.replace(/ /g, '_');
	hCopy = hCopy.replace(/\%20/g, '_');
	hCopy = hCopy.replace(/\(\)$/, '');
	hCopy = hCopy.replace(/\'/g, '');
	
	let el = document.getElementById(hCopy);
	if (el === null)
		{
		let simplerHCopy = h.toLowerCase();
		simplerHCopy = simplerHCopy.replace(/\W/g, '');
		el = document.getElementById(simplerHCopy);
		}
	
	while(el === null && h.length > 0)
		{
		let lastIndexOfSpace = h.lastIndexOf(" ");
		let lastIndexOfPct = h.lastIndexOf("%");
		let trimIndex = (lastIndexOfSpace > lastIndexOfPct) ? lastIndexOfSpace: lastIndexOfPct;
		if (trimIndex > 0)
			{
			h = h.substring(0, trimIndex);
			let hCopy = h;
			hCopy = hCopy.replace(/ /g, '_');
			hCopy = hCopy.replace(/\%20/g, '_');
			el = document.getElementById(hCopy);
			if (el === null)
				{
				if (!isNaN(hCopy))
					{
					reJumpToLineNumber(hCopy);
					break;
					}
				}
			}
		else
			{
			break;
			}
		}
	
	return(el);
}

// Scroll a line into view, based on line number. Synch the TOC too.
async function reJumpToLineNumber(h, delayMsec) {
	if (delayMsec === undefined)
		{
		delayMsec = 0;
		}

	let lineNum = parseInt(h, 10);
	///let lineNum = parseInt(h, 10) - 1;
	if (lineNum < 0)
		{
		lineNum = 0;
		}
	
	// Try for class "imt" tables first (found in .txt files),
	// if not found look for rows in all tables.
	let rows;
	let isText = hasTextExtension();
	if (isText)
		{
		const rowNodes = document.querySelectorAll(`table.${'imt'} tr`);
		rows = Array.from(rowNodes);
		}
	else
		{
		rows = markerMainElement.getElementsByTagName('tr');
		}	

	if (lineNum >= rows.length)
		{
		lineNum = rows.length - 1;
		}

	if (lineNum >= 0)
		{
		let el = rows[lineNum];
		if (el === null)
			{
			// Currently the Editor saves and shows blank lines at the bottom
			// but some Viewers suppress them. Back up the lineNum until
			// we hit an actual existing row. This probably isn't needed
			// thanks to the limit on lineNum above, but I've left it in.
			let revCounter = 0;
			while (el === null && ++revCounter <= 100 && --lineNum >= 0)
				{
				el = rows[lineNum];
				if (el !== null)
					{
					break;
					}
				}
			}
		
		if (lineNum < 0)
			{
			lineNum = 0;
			}
		
		if (el !== null)
			{
			// If inline HTML is present, then we have gone too far, need to back
			// up to the row with id 'RNNN' where NNN is the wanted line number.
			if (isText && el.hasAttribute('id') && lineNum > 0)
				{
				let rowNum = lineNum;
				let rowID = el.id;
				let rowLineStr = rowID.substring(1);
				let rowLineNumber = parseInt(rowLineStr, 10);

				while (rowLineNumber > lineNum && rowNum > 0)
					{
					--rowNum;
					el = rows[rowNum];
					if (el.hasAttribute('id'))
						{
						rowID = el.id;
						rowLineStr = rowID.substring(1);
						rowLineNumber = parseInt(rowLineStr, 10);
						}
					else
						{
						// TEST ONLY
						//console.log("No line id for row |" + rowNum + "|");
						}
					}
				}

			if (delayMsec > 0)
				{
				await delay(delayMsec);
				}

			el.scrollIntoView(true);
			resetTopNavPosition();
			if (!onMobile)
				{
				scrollIndicator();
				}
			else
				{
				scrollMobileIndicator(); // if mobile
				}
			}

		// Restore Table of Contents scrolled position and highlight.
		restoreTocSelection(lineNum);
		}
}

function hasTextExtension() {
	let result = false;
	let extPos = theEncodedPath.lastIndexOf(".");
	if (extPos > 1)
		{
		let ext = theEncodedPath.slice(extPos + 1);
		if (ext === "txt" || ext === "TXT")
			{
			result = true;
			}
		else
			{
			if (typeof weAreStandalone !== 'undefined')
				{
				if (weAreStandalone)
					{
					result = true; // hack, pretend we are .txt in the Viewer
					}
				}
			}
		}
	
	return(result);
}

// Just for Markdown files, go straight to an id.
function mdJump(tocid, lineNum) {
	location.hash = tocid;
}

// Adust the top of "id" (the main text holder) so scrolling will work properly etc.
function setTextViewPosition(rule_id, id) {
	let el = document.getElementById(id);
	if (el === null)
		{
		return;
		}
	let rule = document.getElementById(rule_id);
	let pos = getPosition(rule);
	let rect = rule.getBoundingClientRect();
	let ruleHeight = rect.height;
	let yPos = pos.y + ruleHeight + 8;
	el.style.top = yPos + "px";
}

// Position the main text-holding element.
function positionViewItems() {
	let viewElement = document.getElementById(cmTextHolderName);
	if (viewElement !== null)
		{
		setTextViewPosition("rule_above_editor", cmTextHolderName);
		}
	else
		{
		viewElement = document.getElementById(specialTextHolderName);
		if (viewElement !== null)
			{
			setTextViewPosition("rule_above_editor", specialTextHolderName);
			}
		}
	
	doResize();

}

function finishStartup(reloading = false) {

	if (thePath.match(/\.(txt|log|bat|pod)$/))
		{
		// use lolight highlighting, and process footnote popup math
		putInLolightElements();
		}

	if (!reloading)
		{
		hideIt("search-button");
		hideIt("small-tip");
		
		}
	positionViewItems();
	if (!reloading)
		{
		loadCommonestEnglishWords(); // See commonEnglishWords.js.
		}
	
	setImagesButtonText();
	
	reJump();

	disableDiffsButton(); //showHideDiffs.js

	// Show content after drawing is done.
	// This is work in progress, not perfect.
	setTimeout(function() {
		showMainContent();
		}, 500);

}

// Call back to Viewer service with req=reloadnoncmfile and 'FULLPATH'.
async function reloadNonCM(shortServerName, port, useEditorCache) {

	let theAction = 'http://' + mainIP + ':' + port + '/?req=reloadnoncmfile' + '&FULLPATH=' + encodeURIComponent(thePath) + '&useEditor=' + useEditorCache;
	let contentDiv = document.getElementById('scrollAdjustedHeight');
	if (contentDiv === null)
		{
		let e1 = document.getElementById(errorID);
		e1.innerHTML = '<p>Error, scrollAdjustedHeight div is missing!!</p>';
		return;
		}
	
	try {
		const response = await fetch(theAction);
		if (response.ok)
			{
			let text = await response.text();
			if (text !== ' ')
				{
				prepForReload(useEditorCache);

				contentDiv.innerHTML = text;

				let reloading = true;
				finishReload();
				finishStartup(reloading);
				reJumpAndHighlight(reloading);

				// Redo MathJax since content has changed.
				if (typeof MathJax !== 'undefined')
					{
					if (typeof MathJax.typesetPromise !== 'undefined')
						{
						MathJax.startup.promise.then(() => {
							return MathJax.typesetPromise([contentDiv]);
						});
						
						setTimeout(doPopupMath, 100);
						}
					}

				// Needed for reload, but not for initial load. Arg.
				if (typeof lolight === 'function') {
					lolight();
					}

				// A first attempt at Mermaid refresh
				if (typeof window.mermaid === 'object')
					{
					window.delayedCallMermaid();
					// Older way:
					//await window.mermaid.run();
					//checkAndRunMathJaxAndMermaidForPopups();
					}
				else
					{
					//console.log("mermaid is not defined")
					}

				initializeIndicatorHandling();

				//finishReload(); too late
				startReloadCheck();
				}
			}
		else
			{
			let e1 = document.getElementById(errorID);
			e1.innerHTML = '<p>reloadNonCM bad response received!</p>';
			}
	}
	catch(error) {
		let e1 = document.getElementById(errorID);
		e1.innerHTML = '<p>reloadNonCM connection error :' + error + '!</p>';
	}
}

function prepForReload(useEditorCache) {
	stopReloadCheck();
	if (!useEditorCache)
		{
		// Get line number of first visible line, poke it in sessionStorage.
		let lineNumberStr = getTopLineNumber();
		sessionStorage.setItem('lineNumberStr', lineNumberStr);
		}
}

function getTopLineNumber() {
	let result = "1";
	let el = document.getElementById(cmTextHolderName);
	if (el !== null)
		{
		let lineNum = firstVisibleLineNumber(el);
		result = lineNum.toString();
		}
	
	return(result);
}

function finishReload() {
	markerMainElement = document.getElementById(cmTextHolderName);
	if (markerMainElement === null)
		{
		markerMainElement = document.getElementById("scrollText");
		}
	if (markerMainElement === null)
		{
		markerMainElement = document.getElementById(specialTextHolderName);
		}

	if (markerMainElement !== null)
		{
		markerInstance = new Mark(markerMainElement);
		}

	tocMainElement = document.getElementById("scrollContentsList");

	if (markerMainElement !== null)
		{
		markerMainElement.addEventListener("click", delayedUpdateMarkersAndTOC);
		markerMainElement.addEventListener("dblclick", noteWasDoubleClick);
		window.addEventListener("resize", updateScrollbarMarkers);

		markerMainElement.addEventListener("mouseup", resetTopNavPosition);
		if (tocMainElement !== null)
			{
			tocMainElement.addEventListener("mouseup", resetTopNavPosition);
			}
		}

	addToggleScrollListener();

	delayedReloadDiffs(diffScrollMarkerClass);

	forgetLinesSeen();
	addScrollListenerAndSetMarkdown();

	addTocScrollListener();

	if (typeof resetToggle !== 'undefined')
		{
		resetToggle();
		}
}

// Code block highlighting with lolight, used
// by intramine_viewer.pl and gloss2html.pl.
function putInLolightElements() {
	document.querySelectorAll('td').forEach((el) => {
		putInLolightPreAndClass(el);
	});

	document.querySelectorAll('.footenoteref').forEach((el) => {
		putInLolightPreAndClassForFootnoteRefsSTARTEND(el);
	});

	document.querySelectorAll('.footenoteref').forEach((el) => {
		putInLolightPreAndClassForFootnoteRefs(el);
	});

	document.querySelectorAll('tr.XFOOTNOTEX td').forEach((el) => {
		putInLolightPreAndClassForFootnoteRefsSTARTEND(el);
	});

	document.querySelectorAll('tr.XFOOTNOTEX td').forEach((el) => {
		putInLolightPreAndClassForFootnoteRefs(el);
	});


	if ((typeof weAreStandalone !== 'undefined') && weAreStandalone)
		{
		document.querySelectorAll('.glossary').forEach((el) => {
			putInLolightPreAndClassForFootnoteRefsSTARTEND(el);
			});
	
		document.querySelectorAll('.glossary').forEach((el) => {
			putInLolightPreAndClassForFootnoteRefs(el);
			});
		}	
}

function putInLolightPreAndClass(el) {
	let text = el.innerHTML;

	let codeMarkerPosition = text.indexOf('XSTARTCB');
	if (codeMarkerPosition >= 0)
		{
		// FL = First/Last line of a code block. These are
		// shrunk down, emptied out, and colored gray.
		// Other rows starting with 'STARTCB_' are given
		// a class of 'lolight', and lolight JS styles
		// them up when the document is ready.

		let it = el.textContent;
		if (it.indexOf('XSTARTCB_FLX') == 0)
			{
			el.innerHTML = '';

			// Switched from  reallyshrunkrow, the color was too intrusive.
			el.parentNode.classList.add("shrunkrow");

			el.parentNode.firstElementChild.removeAttribute("n");
			}
		else if (it.indexOf('XSTARTCBX') == 0)
			{
			//text = text.substring(9);
			text = text.replace("XSTARTCBX", "");
			if (it.indexOf('_STARTCB_ENDCODE') == 0)
				{
				text = text.replace("ENDCODE", "");
				}

			text = text.replace("XENDCBX", "");
			
			el.innerHTML = '<pre class="lolight">' + text + '</pre>';
			el.style.backgroundColor = "#f3f3f3";
			}
		}
}

// Not used.
function putInLolightPreAndClassForFootnoteRefsSIMPLE(el) {
	let text = el.innerHTML;

	text = text.replaceAll("XSTARTCB_FLX", "");
	text = text.replaceAll("XSTARTCBX", "<pre class=&quot;lolight&quot; style=&quot;color: DarkRed; background-color: #f3f3f3;&quot;>");
	text = text.replaceAll("XENDCBX", "</pre>");
	el.innerHTML = text;
}

function putInLolightPreAndClassForFootnoteRefsSTARTEND(el) {
	if ((typeof weAreStandalone !== 'undefined') && weAreStandalone)
		{
		if (el.tagName === 'A')
			{
			el = el.parentElement;
			if (el === null)
				{
				return;
				}
			}
		}
	
	let text = el.innerHTML;

	text = text.replaceAll("XSTARTCB_FLX", "");

	el.innerHTML = text;	
}

// repeatedly extract XSTARTCBX...XENDCBX chunks,
// "decode",
// tokenize with lolight.tok(), get the innerHTML,
// "encode",
// and replace what was extracted with that result.
function putInLolightPreAndClassForFootnoteRefs(el) {
	
	if ((typeof weAreStandalone !== 'undefined') && weAreStandalone)
		{
		if (el.tagName === 'A')
			{
			el = el.parentElement;
			if (el === null)
				{
				return;
				}
			}
		}

	let text = el.innerHTML;

	// Fancy approach: decodeURIComponent, apply lolight, encodeURIComponent
	text = text.replace(/XSTARTCBX(.*?)XENDCBX/g, (match) => {return lolightit(match)});

	el.innerHTML = text;
}

// Man, this one was fun.
function lolightit(text) {
	text = text.replace("XSTARTCBX", "");
	text = text.replace("XENDCBX", "");
	
	text = decodeURIComponent(text);
	text = horribleUnescape(text);

	let tokArr = lolight.tok(text);
	let highlightedHtml = lolightTokWrapped(tokArr);
	text = '<pre class="lolight">' + highlightedHtml + '</pre>';
	
	text = horribleEscape(text);
	text = encodeURIComponent(text);
	return(text);
}

function lolightTokWrapped(kv) {
	// Ooops not needed: const kv = text.split(",");
	let newText = '';
	
	for (let i = 0; i < kv.length; ++i)
		{
		let k = kv[i][0];
		let v = kv[i][1];
		let spanClass = 'll-' + k;
		newText += '<span class="' + spanClass + '">' + v + '</span>';
		//newText += "<span class=&quot;" + spanClass + "&quot;>" + v + "</span>";
		//newText += "<span class='" + spanClass + "'>" + v + "</span>";//
		}
	return(newText);
}

let mathJaxPollingTimer = 0;
let mermaidPollingTimer = 0;
function checkAndRunMathJaxAndMermaidForPopups() {
	if ((typeof usingMathJax !== 'undefined') && usingMathJax)
		{
		mathJaxPollingTimer = setInterval(waitAndRunMathJaxForPopups, 200);
		}
}

function waitAndRunMathJaxForPopups() {
	if (typeof MathJax !== 'undefined')
		{
		clearInterval(mathJaxPollingTimer);
		setTimeout(doPopupMath, 100);
		}
}

function doPopupMath() {
	if (thePath.match(/\.(txt|log|bat)$/))
		{
		if (typeof MathJax !== 'undefined')
			{
			document.querySelectorAll('.footenoteref').forEach((el) => {
				putInMathForPopups(el);
			});

			// Do glossary popups too.
			if ((typeof weAreStandalone !== 'undefined') && weAreStandalone)
				{
				document.querySelectorAll('.glossary').forEach((el) => {
						putInMathForPopups(el);
					});
				}

			putGutterDiffMarksForMathJax();
			}
		}
}

function putInMathForPopups(el) {
	if ((typeof weAreStandalone !== 'undefined') && weAreStandalone)
		{
		if (el.tagName === 'A')
			{
			el = el.parentElement;
			if (el === null)
				{
				return;
				}
			}
		}
	
	let text = el.innerHTML;

	// Now MathJax.
	if (typeof MathJax !== 'undefined')
		{
		text = text.replace(/XSTART_MATHX(.*?)XEND_MATHX/g, (match) => {return mathit(match)});
		}
	
	el.innerHTML = text;
}

function mathit(text) {
	text = text.replace("XSTART_MATHX", "");
	text = text.replace("XEND_MATHX", "");
	text = decodeURIComponent(text);
	if (typeof text !== 'undefined' && text !== null)
		{
		text = horribleUnescape(text);

		let rawText = String.raw({ raw: [text] });
		const mathNode = MathJax.tex2chtml(rawText);
		const htmlString = mathNode.outerHTML;
		text = htmlString;
		}
	text = encodeURIComponent(text);

	return(text);
}

function putGutterDiffMarksForMathJax() {
	return;
	document.querySelectorAll('.mathJaxWrapper').forEach((el) => {
		//console.log("mathJaxWrapper");
		let first = el.getAttribute('data-first-line');
		let last = el.getAttribute('data-last-line');
		console.log("F,L: |" + first + "|, |" + last + "|");
	});
}

function doFootnoteMermaidDiagrams() {
	if (thePath.match(/\.(txt|log|bat)$/))
		{
		putInMermaidForPopups();
		//document.querySelectorAll('.footenoteref').forEach(xputInMermaidForPopups);
		document.querySelectorAll('.rawHTML').forEach(putInMermaidForFootnoteBodies);
		}
}

async function putInMermaidForPopups() {
	const elements = document.querySelectorAll(".footenoteref");
	const renderPromises = Array.from(elements).map(async (el, index) => {
		let text = el.innerHTML //textContent
			.replace(/&gt;/g, ">")
			.replace(/&lt;/g, "<");

		if (text.indexOf('XXSTART_MERMAIDXX') >= 0)
			{
			const matches = [...text.matchAll(/XXSTART_MERMAIDXX(.*?)XXEND_MERMAIDXX/gs)];
			for (const match of matches)
				{
				const fullMatchText = match[0];
				try {
				const renderedSvgText = await mermaidit(fullMatchText);
				
				text = text.replace(fullMatchText, renderedSvgText);
				} catch (error) {
					if (window.mermaid.parseError) {
						try { window.mermaid.parseError(); } catch (_) { }
				}
				}
			}
		el.innerHTML = text;
		}
	});
	await Promise.all(renderPromises);
}

async function putInMermaidForFootnoteBodies(el) {
	if (typeof el.innerHTML === 'undefined') {
		return;
	}
	let text = el.innerHTML;


	if (text.indexOf('XXSTART_MERMAIDXX') >= 0) {
		// 1. Convert matchAll into a true array
		const matches = [...text.matchAll(/XXSTART_MERMAIDXX(.*?)XXEND_MERMAIDXX/gs)];
		
		for (const match of matches) {
			// FIX: Extract index 0 to get the actual text string, not the match array object!
			const fullMatchText = match[0]; 
			
			// Await the rendered SVG text from your async function
			const renderedSvgText = await mermaiditForFootnoteBodies(fullMatchText);
			
			// Replace the text in the master string
			text = text.replace(fullMatchText, renderedSvgText);
		}
	}
	
	el.innerHTML = text;
}

async function mermaidit(text) {
	text = text.replace("XXSTART_MERMAIDXX", "");
	text = text.replace("XXEND_MERMAIDXX", "");
	text = decodeURIComponent(text);
	if (typeof text !== 'undefined' && text !== null)
		{
		text = horribleUnescape(text);

		// Apply Mermaid
		text = text.replace('<div class="mermaid">', '');
		text = text.replace('</div>', '');
		let uniqueID = 'merm' + String(mermInt++);
		try {
			const { svg } = await window.mermaid.render(uniqueID, text);
			text = '<div class="mermaid">' + svg + '</div>';
		} catch(error) {
			console.log("Mermaid error, text |" + text + "|");
		}
		}
	text = encodeURIComponent(text);
	
	return(text);
}

async function mermaiditForFootnoteBodies(text) {
	text = text.replace("XXSTART_MERMAIDXX", "");
	text = text.replace("XXEND_MERMAIDXX", "");
	text = decodeURIComponent(text);
	if (typeof text !== 'undefined' && text !== null)
		{
		// Apply Mermaid
		text = text.replace('<div class="mermaid">', '');
		text = text.replace('</div>', '');
		text = text.replaceAll("&gt;", ">"); 
		let uniqueID = 'merm' + String(mermInt++);
		try {
		const { svg } = await window.mermaid.render(uniqueID, text);
		text = '<div class="mermaid">' + svg + '</div>';
		} catch(error) {
			console.log("Mermaid error, text |" + text + "|");
		}
		}
	// Footnote bodies don't want this: text = encodeURIComponent(text);

	return(text);
}

function createElementFromHTML(htmlString) {
	let div = document.createElement('div');
	div.innerHTML = htmlString.trim();

	// Change this to div.childNodes to support multiple top-level nodes
	return div.firstChild; // or div.firstElementChild?
}

function hideIt(id) {
	let el = document.getElementById(id);
	if (el !== null)
		{
		el.style.display = 'none';
		}
}

// Set up for highlighting text, with marks in scrollbar, keeping user's selection
// or expanding it to a word. mark.js (mark.min.js) does the actual marking.
// Marks are used for both the initial highlight items and a user text selection.
let markerInstance = null;
let mouseEvt;

let textMarkerClass = "marker-highlight";
let scrollMarkerClass = "scroll-hilite";
let initialHitsTextMarkersClass = "initial-hits-highlight";
let initialHitsScrollMarkerClass = "initial-scroll-hl";
let toggleHitsButtonID = "sihits";
let initialSearchHitsAreShowing = false;
let currentTextForHighlighting = '';
let justUpdateScrollbar = false;


// Selection management: on a single click, expand to a word. If selection is on one row,
// the <td> holding it is removed before marking, and then restored, complete with selection.
// Done because marking the current selection will collapse it to an insertion point.
let theSelection = {};
theSelection.selectionIsTooBig = false;
theSelection.isDoubleClick = false;
theSelection.doingDoubleClick = false;
theSelection.userDragged = false;
//For LightRange.min.js range representing text selection.
theSelection.ltRange = null;
theSelection.currentSelectionElem = null; // Hide/show this element when marking
theSelection.currentSelPreviousSibling = null; // The target for re-insertion of currentSelectionElem
theSelection.selChildren = []; // Contents of TD containing current selection
theSelection.startNodeIndexes = [];
theSelection.startNodeOffset = 0;
theSelection.endNodeIndexes = [];
theSelection.endNodeOffset = 0;
theSelection.topStartNode = null;
theSelection.topEndNode = null;

let linkClicked = false;
let hintboxClicked = false;
let cmCursorPos = {
	line : -1,
	ch : -1
};

// mark.js mark/unmark options, "done" is fired at the end of the mark/unmark. Normally
// one calls unmark, with unmarkOptions "done" calling the mark function.
let markerOptions = {
	// "element": "span",
	"className" : textMarkerClass,
	"separateWordSearch" : false,
	"acrossElements" : true,
	"done" : function(counter) {
		markHitsInScrollbar(textMarkerClass, scrollMarkerClass);
	}
};
let markerOptionsInitialHits = {
	// "element": "span",
	"className" : initialHitsTextMarkersClass,
	"separateWordSearch" : false,
	"acrossElements" : true,
	"done" : function(counter) {
		markHitsInScrollbar(initialHitsTextMarkersClass, initialHitsScrollMarkerClass);
	}
};

let unmarkOptions = {
	// "element": "span",
	"className" : textMarkerClass,
	"done" : function() {
		removeAllScrollbarHighlights(scrollMarkerClass);
		markCurrentSelection();
	}
};
let unmarkOptionsInitialHits = {
	// "element": "span",
	"className" : initialHitsTextMarkersClass,
	"done" : function() {
		removeAllScrollbarHighlights(initialHitsScrollMarkerClass);
	}
};

if (markerMainElement !== null)
	{
	markerInstance = new Mark(markerMainElement);
	}

// After a click, update markers in text and scroll corresponding TOC element into view.
function delayedUpdateMarkersAndTOC(evt) {
	let doubleClickDelay = doubleClickTime + 100; // milliseconds
	setTimeout(function() {
		updateMarkers(evt);
	}, doubleClickDelay);
	
	scrollTocEntryIntoView(evt, false);
}

// Highlight user's selection, unless it was a click on a link or in the scrollbar, or the
// first click in a double-click, or there's too much text selected to be worth higlighting.
function updateMarkers(evt) {
	if (linkClicked)
		{
		return;
		}
	if (theSelection.isDoubleClick)
		{
		theSelection.isDoubleClick = false;
		theSelection.doingDoubleClick = true;
		return;
		}
	if (markerMainElement === null || evtIsInScrollbar(evt))
		{
		return;
		}

	// No marking if selection is "too big" (spreads over more than one line).
	theSelection.selectionIsTooBig = selectionIsTooBig();
	
	if (!justUpdateScrollbar && currentSelectionTouchesLink())
		{
		theSelection.doingDoubleClick = false;
		return;
		}

	mouseEvt = evt;
	
	theSelection.userDragged = false;

	// full highlight, selection, and scrollbar marking
	if (!justUpdateScrollbar && !theSelection.selectionIsTooBig) 
		{
		storeSelection();
		// Get current text to highlight, or set theSelection.selectionTooBig = true.
		// Also set current text to "" if it's fewer than three characters, meaning remove
		// all markers and don't mark anything new or change the selection (this is a way to
		// clear markers).
		currentTextForHighlighting = getCurrentTextForMarkup();
		
		hideSelectionRow(); // Don't mark up row where text is selected
		
		markerInstance.unmark(unmarkOptions);
		}
	else if (justUpdateScrollbar)
		{
		removeAllScrollbarHighlights(scrollMarkerClass);
		markHitsInScrollbar(textMarkerClass, scrollMarkerClass);
		}

	// Show hint for Go to definition.
	if (!theSelection.selectionIsTooBig)
		{
		let text = window.getSelection().toString();
		showDefinitionHint(text, evt);
		}

	theSelection.doingDoubleClick = false;
	justUpdateScrollbar = false;
}

//See intramine_viewer.pl#InitialHighlightItems().
function highlightInitialItems() {
	if (markerMainElement !== null && highlightItems.length > 0)
		{
		for (let i = 0; i < highlightItems.length; ++i)
			{
			markerInstance.mark(highlightItems[i], markerOptionsInitialHits);
			}
		initialSearchHitsAreShowing = true;
		let toggleButton = document.getElementById(toggleHitsButtonID);
		if (toggleButton !== null)
			{
			toggleButton.value = "Hide Initial Hits";
			}
		}
}

function removeInitialHighlights() {
	if (markerMainElement !== null && highlightItems.length > 0)
		{
		for (let i = 0; i < highlightItems.length; ++i)
			{
			markerInstance.unmark(unmarkOptionsInitialHits);
			}
		initialSearchHitsAreShowing = false;
		let toggleButton = document.getElementById(toggleHitsButtonID);
		if (toggleButton !== null)
			{
			toggleButton.value = "Show Initial Hits";
			}
		}
}

function toggleInitialSearchHits() {
	if (initialSearchHitsAreShowing)
		{
		removeInitialHighlights();
		}
	else
		{
		highlightInitialItems();
		}
}

function noteWasDoubleClick(evt) {
	//let nons = '';
	theSelection.isDoubleClick = true;
}

function updateScrollbarMarkers() {
	justUpdateScrollbar = true;
	updateMarkers(null);
}

// This is called by mark.js after an unmark, see unmarkOptions above.
function markCurrentSelection() {

	if (currentTextForHighlighting !== "")
		{
		markerInstance.mark(currentTextForHighlighting, markerOptions);
		}
	
	showSelectionRow(); // Restore visibiliy of element containing current user selecton.
	
	showStoredSelections();

	theSelection.userDragged = false;
}

function getCurrentTextForMarkup() {
	let result = getSelectionText();

	return (result);
}

// Get text for marking, unless it's too big to be worth marking. This is a bit of a gamble,
// but a "too big" selection usually means the user is just intending to copy some text,
// not see other instances of it in the same file.
function getSelectionText() {
	let text = "";
	
	theSelection.userDragged = false;
	
	if (window.getSelection && !theSelection.doingDoubleClick)
		{
		let currSelection = window.getSelection();
		if (!theSelection.selectionTooBig)
			{
			text = currSelection.toString();
			if (text !== '')
				{
				theSelection.userDragged = true;
				}
			}
		else
			{
			theSelection.userDragged = true;
			}
		}

	
	if (!theSelection.selectionTooBig && !theSelection.userDragged)
		{
		// Empty selection: expand to nearest word.
		if (text === '')
			{
			//text = expandSelectionToWordIfPossible();
			let wordObj = expandSelectionToWordIfPossible();
			text = wordObj.theWord;
			if (typeof text === 'undefined')
				{
				text = '';
				}
			if (text !== '')
				{
				let beginOffset = wordObj.theBegin;
				let endOffset = wordObj.theEnd;
				// Re-capture the selection for later restoration.
				if (typeof theSelection.ltRange !== 'undefined')
					{
					try  {
						let startContainer = theSelection.ltRange.startContainer;
						theSelection.ltRange.setStart(startContainer, beginOffset);
						theSelection.ltRange.setEnd(startContainer, endOffset);
						}
					catch(e) {
						; // not much we can do.
						}
					}
				}
			}
		}

	// Avoid highlighting just one or two characters. Or a common English word (top 100);
	if (text.length <= 2 || (text.length > 2 && isCommonEnglishWord(text)))
		{
		text = "";
		}

	return text;
}


// "Too big" means selected text spreads across two or more lines.
// Or we're in a CODE block and more than a word is selected.
function selectionIsTooBig() {
	let selectionTooBig = false;
	let withinPRE = false;
	let currSelection = window.getSelection();
	let rangeCount = currSelection.rangeCount;
	if (rangeCount > 0)
		{
		let currRange = currSelection.getRangeAt(0);
		let commonA = currRange.commonAncestorContainer;
		let tdElem = commonA;
		
		while (tdElem !== null && tdElem.nodeName !== "TD")
			{
			if (tdElem.nodeName === "PRE")
				{
				withinPRE = true;
				}
			tdElem = tdElem.parentNode;
			}
		if (tdElem === null)
			{
			selectionTooBig = true;
			}
		else
			{
			if (withinPRE)
				{
				let text = window.getSelection().toString();
				if (containsMoreThanOneWord(text))
					{
					selectionTooBig = true;
					}
				}
			}
		}

	return (selectionTooBig);
}

function containsMoreThanOneWord(text) {
	let result = false;
	let nonWordHitPosition = text.search(/\W/);
	if (nonWordHitPosition >= 0) // more than just a word is there
		{
		result = true;
		}

	return(result);
}

function currentSelectionTouchesLink() {
	let result = false;
	let currSelection = window.getSelection();
	let rangeCount = currSelection.rangeCount;
	if (rangeCount > 0)
		{
		let currRange = currSelection.getRangeAt(0);
		let nodes = getNodesInRange(currRange);
		for (let i = 0; i < nodes.length; ++i)
			{
			if (nodes[i].nodeName === "A")
				{
				result = true;
				break;
				}
			}
		}
	
	return(result);
}

function getNextNode(node) {
    if (node.firstChild)
        return node.firstChild;
    while (node)
    {
        if (node.nextSibling)
            return node.nextSibling;
        node = node.parentNode;
    }
}

function getNodesInRange(range) {
    var start = range.startContainer;
    var end = range.endContainer;
    var commonAncestor = range.commonAncestorContainer;
    var nodes = [];
    var node;

    // Walk parent nodes from start to common ancestor.
    for (node = start.parentNode; node; node = node.parentNode)
    {
        nodes.push(node);
        if (node == commonAncestor)
            break;
    }
    nodes.reverse();

    // Walk children and siblings from start until end is found.
    for (node = start; node; node = getNextNode(node))
    {
        nodes.push(node);
        if (node == end)
            break;
    }

    return nodes;
}

function expandSelectionToWordIfPossible() {
	return (getFullWord(mouseEvt)); // see wordAtInsertionPt.js

}

// Add handlers for marker updating etc.
if (markerMainElement !== null)
	{
	markerMainElement.addEventListener("click", delayedUpdateMarkersAndTOC);
	markerMainElement.addEventListener("dblclick", noteWasDoubleClick);
	window.addEventListener("resize", updateScrollbarMarkers);

	markerMainElement.addEventListener("mouseup", resetTopNavPosition);
	if (tocMainElement !== null)
		{
		tocMainElement.addEventListener("mouseup", resetTopNavPosition);
		}
	}

// Show/hide highlight markers on scroll bar.

function removeAllScrollbarHighlights(mClass) {
	removeElementsByClass(mClass);
}

function removeElementsByClass(className) {
	let elements = document.getElementsByClassName(className);
	while (elements.length > 0)
		{
		elements[0].parentNode.removeChild(elements[0]);
		}
}

// Put little rectangles in the scrollbar region, placed vertically in proportion to
// where the selected text occurrences happen in the document.
function markHitsInScrollbar(textClassName, scrollHitClassName) {	
	let rect = markerMainElement.getBoundingClientRect();
	let yTop = rect.top;
	let yBottom = rect.bottom;
	let textViewableHeight = yBottom - yTop;
	// Fine-tuning: gray area of scrollbar is shortened by the up and down arrows, and starts
	// after the top arrow. There are no arrows on an iPad.
	let mainScrollY = markerMainElement.scrollTop;
	let mainScrolllHeight = markerMainElement.scrollHeight;
	// let usableTextHeight = textViewableHeight - 2*arrowHeight;

	let viewWidth = rect.right - rect.left;
	let widthDifference = viewWidth - markerMainElement.clientWidth;
	let heightDifference = textViewableHeight - markerMainElement.clientHeight;
	let haveVerticalScroll = (widthDifference > 2) ? true : false;
	let haveHorizontalScroll = (heightDifference > 2) ? true : false;

	let arrowHeight = 18;
	let arrowMultiplier = 2;
	if (typeof window.ontouchstart !== 'undefined')
		{
		arrowHeight = 2;
		}
	else
		{
		if (haveVerticalScroll)
			{
			if (widthDifference > 6.0 && widthDifference < 30.0)
				{
				//arrowHeight = Math.round(widthDifference) + 1;
				arrowHeight = widthDifference;
				}
			if (haveHorizontalScroll)
				{
				arrowMultiplier = 3;
				}
			}
		else
			{
			arrowHeight = 0;
			}
		}
	
	// arrowHeight is no  more in modern browser.
	arrowHeight = 0;

	let usableTextHeight = textViewableHeight - arrowMultiplier * arrowHeight;
	
	let elements = document.getElementsByClassName(textClassName);
	for (let i = 0; i < elements.length; ++i)
		{
		let hitElement = elements[i];
		let elementBoundRect = hitElement.getBoundingClientRect();
		let textHitY = elementBoundRect.top;
		let positionInDoc = mainScrollY + textHitY - yTop;
		let positionRatio = positionInDoc / mainScrolllHeight;
		let relativeMarkerPos = positionRatio * usableTextHeight;
		let absMarkerPos = relativeMarkerPos + yTop + arrowHeight;

		let mk = document.createElement("mark");
		mk.setAttribute("class", scrollHitClassName);
		mk.style.top = absMarkerPos + "px";
		markerMainElement.appendChild(mk);
		}
}

function delayedMarkDiffsInScrollbar(scrollHitClassName) {	
	// Remove any current scroll markers (for when we are reloading).
	removeElementsByClass(scrollHitClassName);

	let numDiffArrayEntries = textDiffChangedLines.length;
	if (numDiffArrayEntries === 0)
		{
		maintainShowHideDiffs();
		return;
		}

	// Light themes want a slightly whiter thumb for diff markers to show up.
	// Revision, this is done unconditionally in non_cm_text.css.
	// if (!themeIsDark)
	// 	{
	// 	markerMainElement.style.setProperty('scrollbar-color', 'lightgray white');
	// 	}
	
	let rect = markerMainElement.getBoundingClientRect();
	let yTop = rect.top;
	let yBottom = rect.bottom;
	let textViewableHeight = yBottom - yTop;
	// Fine-tuning: gray area of scrollbar is shortened by the up and down arrows, and starts
	// after the top arrow. There are no arrows on an iPad.
	let mainScrollY = markerMainElement.scrollTop;
	let mainScrolllHeight = markerMainElement.scrollHeight;
	// let usableTextHeight = textViewableHeight - 2*arrowHeight;

	let viewWidth = rect.right - rect.left;
	let widthDifference = viewWidth - markerMainElement.clientWidth;
	let heightDifference = textViewableHeight - markerMainElement.clientHeight;
	let haveVerticalScroll = (widthDifference > 2) ? true : false;
	let haveHorizontalScroll = (heightDifference > 2) ? true : false;

	let arrowHeight = 18;
	let arrowMultiplier = 2;
	if (typeof window.ontouchstart !== 'undefined')
		{
		arrowHeight = 2;
		}
	else
		{
		if (haveVerticalScroll)
			{
			if (widthDifference > 6.0 && widthDifference < 30.0)
				{
				//arrowHeight = Math.round(widthDifference) + 1;
				arrowHeight = widthDifference;
				}
			if (haveHorizontalScroll)
				{
				arrowMultiplier = 3;
				}
			}
		else
			{
			arrowHeight = 0;
			}
		}
	
	// arrowHeight is no more in modern browsers.
	arrowHeight = 0;

	let usableTextHeight = textViewableHeight - arrowMultiplier * arrowHeight;

	for (let i = 0; i < numDiffArrayEntries; ++i)
		{
		let lineTypeNum = textDiffChangedLines[i];
		if (lineTypeNum === '0' || lineTypeNum === '')
			{
			continue;
			}
		let lineType = lineTypeNum.substr(0, 1); // 'N', 'D', 'C'
		let lineNum = lineTypeNum.substr(1);
		lineNum = parseInt(lineNum, 10);
		if (lineNum === 0 || (lineType !== 'N' && lineType !== 'D'))
			{
			continue;
			}
		
		let elem = document.getElementById("R" + lineNum);
		if (elem === null)
			{
			elem = getNonBodyElementForLineNum(lineNum);
			}
		if (elem !== null)
			{
			let elementBoundRect = elem.getBoundingClientRect();
			let textHitY = elementBoundRect.top;
			let positionInDoc = mainScrollY + textHitY - yTop;
			let positionRatio = positionInDoc / mainScrolllHeight;
			let relativeMarkerPos = positionRatio * usableTextHeight;
			let absMarkerPos = relativeMarkerPos + yTop + arrowHeight;
	
			let mk = document.createElement("mark");
			mk.setAttribute("class", scrollHitClassName);
			mk.style.top = absMarkerPos + "px";
			markerMainElement.appendChild(mk);
			}
		}

	maintainShowHideDiffs();
}

// Delayed, to allow MathJax and Mermaid to finish rendering.
function markDiffsInScrollbar(scrollHitClassName) {
	setTimeout(function() {
		delayedMarkDiffsInScrollbar(scrollHitClassName);
		}, 3000);
}

// For raw HTML chunks and footnote bodies, retrieve elements based on having
// custom data-first-line and data-last-line attributes.
// Check if lineNum is in that range, return found element or null.
function getNonBodyElementForLineNum(lineNum) {
	let elements = document.querySelectorAll('[data-first-line]');
	if (elements.length > 0)
		{
		for (let element of elements)
			{
			let first = element.getAttribute('data-first-line');
			let last = element.getAttribute('data-last-line');
			if (first !== null && last !== null)
				{
				first = parseInt(first, 10);
				last = parseInt(last, 10);
				if (lineNum >= first && lineNum <= last)
					{
					return(element);
					}
				}
			}
		}
	
	return(null);
}

async function delayedReloadDiffs(scrollHitClassName) {
	setTimeout(function() {
		reloadDiffs(scrollHitClassName);
		}, 500);
}

async function reloadDiffs(scrollHitClassName) {
	let theAction = 'http://' + mainIP + ':' + ourServerPort + '/?req=reloadDiffs' + '&FULLPATH=' + encodeURIComponent(thePath);

	document.querySelectorAll('.diffRowGutterMarker').forEach(el => {
		let nAttr = el.getAttribute('n');
		if (nAttr !== null)
			{
			let strippedN = nAttr.split(" ")[0];
			el.setAttribute('n', strippedN);
			}
		el.removeEventListener('click', diffMarkerClicked);
		el.removeEventListener('mouseover', overDiffMarker);
		el.removeEventListener('mouseout', outOfDiffMarker);
		el.classList.remove('diffRowGutterMarker');
	  });


	document.querySelectorAll('.diffGutterMarker').forEach(el => {
		el.classList.remove('diffGutterMarker');
	  });
	document.querySelectorAll('.diffGutterMarkerForFootnotes').forEach(el => {
		el.classList.remove('diffGutterMarkerForFootnotes');
	  });
	  document.querySelectorAll('.diffGutterMarkerMathJax').forEach(el => {
		el.classList.remove('diffGutterMarkerMathJax');
	  });

	if (typeof textDiffChangedLines === 'undefined')
		{
		console.log("textDiffChangedLines is undefined!");
		return;
		}
	textDiffChangedLines.length = 0;

	try {
		const response = await fetch(theAction);
		if (response.ok)
			{
			let text = await response.text();
			if (text !== ' ')
				{
				const diffs = text.split(",");
				const diffsLen = diffs.length;
				for (let i = 0; i < diffsLen; ++i)
					{
					let type = diffs[i].substring(0, 1);
					let lineNum = diffs[i].substring(1);
					let rowID = 'R' + lineNum;
					let rowElem = document.getElementById(rowID);
					if (rowElem !== null && hasClass(rowElem, 'shrunkrow'))
						{
						let lnum = parseInt(lineNum, 10);
						--lnum;
						lineNum = lnum.toString();
						rowID = 'R' + lineNum;
						rowElem = document.getElementById(rowID);
						}
					if (rowElem !== null)
						{
						let firstTD = rowElem.firstChild;
						if (firstTD !== null)
							{
							let lnum = parseInt(lineNum, 10);
							let spacer = '';
							if (lnum < 10)
								{
								spacer = '   ';
								}
							else if (lnum < 100)
								{
								spacer = '  ';
								}
							else if (lnum < 1000)
								{
								spacer = ' ';
								}
							if (type === 'N')
								{
								firstTD.setAttribute('n', lineNum + spacer + '|');
								firstTD.addEventListener("click", diffMarkerClicked);
								firstTD.addEventListener("mouseover", overDiffMarker);
								firstTD.addEventListener("mouseout", outOfDiffMarker);
								firstTD.classList.add("diffRowGutterMarker");
								}
							else if (type === 'D')
								{
								firstTD.setAttribute('n', lineNum + spacer + '▸');
								firstTD.addEventListener("click", diffMarkerClicked);
								firstTD.addEventListener("mouseover", overDiffMarker);
								firstTD.addEventListener("mouseout", outOfDiffMarker);
								firstTD.classList.add("diffRowGutterMarker");
								}
							}

						textDiffChangedLines.push(diffs[i]);
						}
					}

				// Now look for raw HTML and footnote changes.
				let elements = document.querySelectorAll('[data-first-line]');
				if (elements.length > 0)
					{
					elements.forEach((element) => 
						{
						let first = element.getAttribute('data-first-line');
						let last = element.getAttribute('data-last-line');
						if (first !== null && last !== null)
							{
							first = parseInt(first, 10);
							last = parseInt(last, 10);
							for (let i = 0; i < diffsLen; ++i)
								{
								let type = diffs[i].substring(0, 1);
								let lineNum = diffs[i].substring(1);
								let lnum = parseInt(lineNum, 10);
								if (lnum >= first && lnum <= last)
									{
									let gutterClass = 'diffGutterMarkerForFootnotes';
									if (hasClass(element, 'rawHTML'))
										{
										gutterClass = 'diffGutterMarker';
										}
									else if (hasClass(element, 'mathJaxWrapper'))
										{
										gutterClass = 'diffGutterMarkerMathJax';
										}
									element.classList.add(gutterClass);
									element.addEventListener("click", nonBodyMarkerClicked);
									element.addEventListener("mouseover", overNonBodyMarker);
									element.addEventListener("mouseout", outOfNonBodyMarker);
									textDiffChangedLines.push(diffs[i]);
									}
								}
							}
						});
					}
				}
			}
		else
			{
			let e1 = document.getElementById(errorID);
			e1.innerHTML = '<p>reloadDiffs bad response received!</p>';
			}
	}
	catch(error) {
		let e1 = document.getElementById(errorID);
		e1.innerHTML = '<p>reloadDiffs connection error :' + error + '!</p>';
	}
}

function evtIsInScrollbar(evt) {
	let result = false;
	if (evt !== null)
		{
		if (evt.offsetX >= markerMainElement.clientWidth
				|| evt.offsetY >= markerMainElement.clientHeight)
			{
			// Mouse down over scroll element
			result = true;
			}
		}
	return (result);
}

// Remember the element that starts the selection.
function storeSelection() {
	theSelection.ltRange = lightrange.saveSelection();
}

// Look at siblings of startElement, advance until element does not contain a <mark> subelement.
function showStoredSelections() {
	lightrange.restoreSelection(theSelection.ltRange);
}

function saveSelection() {
	if (window.getSelection) {
	    var sel = window.getSelection();
	    if (sel.getRangeAt && sel.rangeCount) {
	        return sel.getRangeAt(0);
	    }
	} else if (document.selection && document.selection.createRange) {
	    return document.selection.createRange();
	}
return null;
}

// Set theSelection.currentSelectionElem to TD holding selection, 
// and clone and remove the TD - only if not "too big".
function hideSelectionRow() {
	theSelection.currentSelectionElem = null;
	theSelection.currentSelPreviousSibling = null;
	if (theSelection.selectionIsTooBig)
		{
		return;
		}

	let currSelection = window.getSelection();
	let rangeCount = currSelection.rangeCount;
	if (rangeCount > 0)
		{
		let currRange = currSelection.getRangeAt(0);
		let commonA = currRange.commonAncestorContainer;
		let tdElem = commonA;
		
		while (tdElem !== null && tdElem.nodeName !== "TD")
			{
			tdElem = tdElem.parentNode;
			}
		if (tdElem === null)
			{
			selectionTooBig = true;
			}
		else
			{
			theSelection.currentSelectionElem = tdElem;
			theSelection.currentSelPreviousSibling = theSelection.currentSelectionElem.previousSibling;
			}
		}

	if (theSelection.currentSelectionElem !== null)
		{
		let currSelTD = theSelection.currentSelectionElem;
		let i = 0;
		theSelection.selChildren = [];
		
		findRangeTopContainers();
		
		let tdChildNodes = currSelTD.childNodes;
		for  (let j = 0; j < tdChildNodes.length; ++j)
			{
			
			if (tdChildNodes[j] === theSelection.topStartNode)
				{
				recordStartSelIndexes(j, tdChildNodes[j]);
				}

			if (tdChildNodes[j] === theSelection.topEndNode)
				{
				recordEndSelIndexes(j, tdChildNodes[j]);
				}
			}
		
		
		while (theSelection.currentSelectionElem.firstChild)
			{
			theSelection.selChildren[i++] = theSelection.currentSelectionElem.firstChild.cloneNode(true);
			theSelection.currentSelectionElem.removeChild(theSelection.currentSelectionElem.firstChild);
			}
		}
	}

function findRangeTopContainers() {
	let topStartNode = theSelection.ltRange.startContainer;
	while (topStartNode !== null && topStartNode.parentNode !== null && topStartNode.parentNode.nodeName !== "TD")
		{
		topStartNode = topStartNode.parentNode;
		}
	
	let topEndNode = theSelection.ltRange.endContainer;
	while (topEndNode !== null && topEndNode.parentNode !== null && topEndNode.parentNode.nodeName !== "TD")
		{
		topEndNode = topEndNode.parentNode;
		}
	
	theSelection.topStartNode = topStartNode;
	theSelection.topEndNode = topEndNode;
}

function recordStartSelIndexes(topIdx, topNode) {
	theSelection.startNodeIndexes = [];
	let topStartNode = theSelection.ltRange.startContainer;
	
	while (topStartNode !== null && topStartNode !== topNode
			&& topStartNode.parentNode.nodeName !== "TD")
		{
		// Figure out where we are in list of parent's children
		let parentNode = topStartNode.parentNode;
		let kids = parentNode.childNodes;
		for (let i = 0; i < kids.length; ++i)
			{
			if (kids[i] === topStartNode)
				{
				theSelection.startNodeIndexes.unshift(i);
				}
			}
		topStartNode = topStartNode.parentNode;
		}
	theSelection.startNodeIndexes.unshift(topIdx);
	theSelection.startNodeOffset = theSelection.ltRange.startOffset;
}

function recordEndSelIndexes(topIdx, topNode) {
	theSelection.endNodeIndexes = [];
	let topStartNode = theSelection.ltRange.startContainer;
	
	while (topStartNode !== null && topStartNode !== topNode
			&& topStartNode.parentNode.nodeName !== "TD")
		{
		// Figure out where we are in list of parent's children
		let parentNode = topStartNode.parentNode;
		let kids = parentNode.childNodes;
		for (let i = 0; i < kids.length; ++i)
			{
			if (kids[i] === topStartNode)
				{
				theSelection.endNodeIndexes.unshift(i);
				}
			}
		topStartNode = topStartNode.parentNode;
		}
	theSelection.endNodeIndexes.unshift(topIdx);
	theSelection.endNodeOffset = theSelection.ltRange.endOffset;
}

// Restore display of any TD element holding the current selection.
function showSelectionRow() {
	if (theSelection.currentSelectionElem !== null && theSelection.selChildren.length)
		{
		for (let i = 0; i < theSelection.selChildren.length; ++i)
			{
			theSelection.currentSelectionElem.appendChild(theSelection.selChildren[i]);
			
			
			if (i === theSelection.startNodeIdx)
				{
				let node = theSelection.currentSelectionElem.lastChild;
				theSelection.ltRange.setStart(node, theSelection.startNodeOffset);
				}
			if (i === theSelection.endNodeIdx)
				{
				let node = theSelection.currentSelectionElem.lastChild;
				theSelection.ltRange.setEnd(node, theSelection.endNodeOffset);
				}
			}
		
		restoreRangeStartsAndEnds();
		}
}

function restoreRangeStartsAndEnds() {
	let topNode = theSelection.currentSelectionElem;
	
	let drillDownNode = topNode;

	if (typeof drillDownNode === 'undefined')
		{
		return;
		}

	for (let i = 0; i < theSelection.startNodeIndexes.length; ++i)
		{
		drillDownNode = drillDownNode.childNodes[theSelection.startNodeIndexes[i]];
		}
	theSelection.ltRange.setStart(drillDownNode, theSelection.startNodeOffset);
	
	drillDownNode = topNode;
	for (let i = 0; i < theSelection.endNodeIndexes.length; ++i)
		{
		drillDownNode = drillDownNode.childNodes[theSelection.endNodeIndexes[i]];
		}
	theSelection.ltRange.setEnd(drillDownNode, theSelection.endNodeOffset);
}

// Skip along through childNodes until we hit a MARK and accumulated offset is
// >= targetOffset.
// Returns MARK node or null in [0], accumulated textLength in [1].
function markToSelect(node, textLength, targetOffset, markerNode) {
	if (markerNode !== null)
		{
		return ([ markerNode, textLength ]);
		}
	let lengthSoFar = textLength;
	let tagName = node.nodeName;
	if (tagName === "MARK")
		{
		let markLength = node.textContent.length;
		if (lengthSoFar + markLength >= targetOffset)
			{
			return ([ node, lengthSoFar + markLength ]);
			}
		}

	// Still here, go deeper.
	let numChildren = node.childNodes.length;
	if (numChildren == 0)
		{
		lengthSoFar += node.textContent.length;
		}
	else
		{
		for (let i = 0; i < node.childNodes.length; ++i)
			{
			let markNodeToSelectArray =
					markToSelect(node.childNodes[i], lengthSoFar, targetOffset, markerNode);
			lengthSoFar = markNodeToSelectArray[1];
			if (markNodeToSelectArray[0] !== null)
				{
				markerNode = markNodeToSelectArray[0];
				break;
				}
			}
		}

	return ([ markerNode, lengthSoFar ]);
}

// Link clicked means don't update markers for user's text selection.
function notelinkClicked(evt) {
	if (hintboxClicked)
		{
		hintboxClicked = false;
		return;
		}
	linkClicked = false;

	let target = evt.target || null;
	// Click might be on an "edit" pencil (edit1.png), move up to parent.
	if (target !== null && target.nodeName === "IMG")
		{
		target = target.parentNode;
		}
	if (target !== null && target.nodeName === "A")
		{
		linkClicked = true;
		}
	else
		{
		if (typeof target.id !== 'undefined')
			{
			if (target.id === "hintbox")
				{
				linkClicked = true;
				}
			}
		}
}

// The "hint" box shows a possibly reduced view of an image in text views. On an iPad,
// it's clickable. If clicked, we treat it as a click on a link and don't change the
// marked text.
function noteHintboxClicked() {
	hintboxClicked = true;
	linkClicked = true;
}

// Match braces, for Perl only.
const braceElements = [];
const braceSearchLinesMax = 1000;

function matchBraces() {
	removeBraceHighlights();

	let dir = 0;
	let withinPRE = false;
	let currSelection = window.getSelection();
	let rangeCount = currSelection.rangeCount;
	if (rangeCount === 1)
		{
		let currRange = currSelection.getRangeAt(0);
		let commonA = currRange.commonAncestorContainer;
		let tdElem = commonA;
			
		while (tdElem !== null && tdElem.nodeName !== "TD")
			{
			if (tdElem.nodeName === "PRE")
				{
				withinPRE = true;
				// PRE is not currently handled.
				return;
				}
			tdElem = tdElem.parentNode;
			}
		
		if (tdElem !== null)
			{
			let tdChildren = tdElem.children;
			for (let i = 0; i < tdChildren.length; ++i)
				{
				if (tdChildren[i].nodeName === "SPAN")
					{
					let classes = tdChildren[i].className;
					if (classes.indexOf('Symbol') >= 0 && classes.indexOf('b-') >= 0)
						{
						// Contains curly brace { or }
						let brace = tdChildren[i].textContent; // or innerHTML?
						if (brace === '{')
							{
							dir = 1;
							}
						else if (brace === '}')
							{
							dir = 2;
							}
						// else serious error somewhere
						// Remember and highlight the span.
						addClass(tdChildren[i], 'brace-highlight');
						// Put color on the TD for line number.
						addClass(tdElem.previousSibling, 'brace-line-highlight');
						braceElements.push(tdElem);

						// Now find, remember, and highlight the other end.
						let braceClassMatches = classes.match(/(b-\d+)/i);
						if (braceClassMatches !== null)
							{
							let braceClass = braceClassMatches[1];
							doOtherBrace(tdElem, dir, braceClass);
							}
						break;
						}
					}
				}
			}
		}
	
		if (dir > 0)
			{
			;//console.log("braceSeen: " + braceSeen);
			}
		
		return(dir);
	}

function removeBraceHighlights() {
	while (braceElements.length > 0)
		{
		let tdElem = braceElements.pop();
		removeClass(tdElem.previousSibling, 'brace-line-highlight');
		let tdChildren = tdElem.children;
		for (let i = 0; i < tdChildren.length; ++i)
			{
			removeClass(tdChildren[i], 'brace-highlight');
			}
		}
}

// dir: 1 == down/forward, 2 == back/upwards
function doOtherBrace(firstTD, dir, braceClass) {
	let parent = firstTD.parentElement;
	if (parent === null)
		{
		return;
		}

	let prevTR = parent;
	let foundIt = false;
	let counter = 0;
	while (prevTR !== null && !foundIt)
		{
		if (prevTR.firstChild !== null)
			{
			let tdElem = prevTR.firstChild.nextSibling;
			if (tdElem !== null)
				{
				let tdChildren = tdElem.children;
				for (let i = 0; i < tdChildren.length; ++i)
					{
					if (tdChildren[i].nodeName === "SPAN")
						{
						let classes = tdChildren[i].className;
						if (classes.indexOf('Symbol') >= 0 && classes.indexOf(braceClass) >= 0)
							{
							if (counter > 0 || classes.indexOf('brace-highlight') < 0)
								{
								addClass(tdChildren[i], 'brace-highlight');
								// Put color on the TD for line number.
								addClass(tdElem.previousSibling, 'brace-line-highlight');
								braceElements.push(tdElem);
								foundIt = true;
								break;
								}
							}
						}
					}
				// No good, with too many line numbers colored, removal is glitchy.
				//addClass(tdElem.previousSibling, 'brace-line-highlight');
				braceElements.push(tdElem);
				}
			else
				{
				break;
				}
			if (++counter >= braceSearchLinesMax)
				{
				removeBraceHighlights();
				break;
				}

			}
		prevTR = (dir === 1) ? prevTR.nextSibling : prevTR.previousSibling;
		}
}

let addHintTimer; // onMobile, to keep trying addHintboxListener() until it succeeds.

function addHintboxListener() {
	let tooltipElement = document.getElementById("hintbox");
	if (tooltipElement !== null)
		{
		tooltipElement.addEventListener("touchstart", noteHintboxClicked);
		clearInterval(addHintTimer);
		}
}

// Jump from footnote/citation reference to the note,
// remembering the line number we came from.
function scrollToFootnote(newIndexId, refLineNumber) {
	let noteElement = document.getElementById(newIndexId);
	if (noteElement !== null)
		{
		localStorage.setItem(thePath + '?' + 'noteRefLine' , refLineNumber);
		noteElement.scrollIntoView();
		}
}

// Scroll (jump) from footnote back to the reference that triggered
// the jump. If none, pot luck.
function scrollBackToFootnoteRef(ourAnchor) {
	let refLine = localStorage.getItem(thePath + '?' + 'noteRefLine');
	if (refLine !== null)
		{
		reJumpToLineNumber(refLine, 0);
		}
	// else try for the first reference
	else
		{
		let id = ourAnchor.href;
		if (id !== null)
			{
			let idProperPos = id.indexOf('fnref');
			if (idProperPos >= 0)
				{
				let firstrefId = id.substring(idProperPos + 5);
				firstrefId = 'fnref' + firstrefId;
				let firstRef = document.getElementById(firstrefId);
				if (firstRef !== null)
					{
					firstRef.scrollIntoView();
					}
				}
			}
		}
}

// Hide/show content during load to reduce flicker.
function hideMainContent() {
	return;
	let elem = document.getElementById("scrollContentsList");
	if (elem !== null)
		{
		elem.style.visibility = "hidden";
		}
	elem = document.getElementById("panes-separator");
	if (elem !== null)
		{
		elem.style.visibility = "hidden";
		}
	elem = document.getElementById("scrollTextRightOfContents");
	if (elem !== null)
		{
		elem.style.visibility = "hidden";
		}
	elem = document.getElementById("scrollAdjustedHeight");
	if (elem !== null)
		{
		elem.style.visibility = "hidden";
		}
}

function showMainContent() {
	let elem = document.getElementById("scrollContentsList");
	if (elem !== null)
		{
		elem.style.visibility = "visible";
		}
	elem = document.getElementById("panes-separator");
	if (elem !== null)
		{
		elem.style.visibility = "visible";
		}
	elem = document.getElementById("scrollTextRightOfContents");
	if (elem !== null)
		{
		elem.style.visibility = "visible";
		}
	elem = document.getElementById("scrollAdjustedHeight");
	if (elem !== null)
		{
		elem.style.visibility = "visible";
		}
}

if (onMobile)
	{
	addHintTimer = setInterval(addHintboxListener, 200);
	}

document.addEventListener("mousedown", notelinkClicked);

if (thePath.match(/\.(pl|pm|cgi|t)$/i))
	{
	document.addEventListener("mouseup", matchBraces);
	}

ready(finishStartup);


if (((typeof usingMathJax !== 'undefined') && usingMathJax) || ((typeof usingMermaid !== 'undefined') && usingMermaid))
	{
	ready(checkAndRunMathJaxAndMermaidForPopups);
	}