/**
 * indicator.js: Mainly a scroll indicator for PCs and iPads in non-codemirror views (text, perl etc).
 */

// 'indicator is for mobile', 'indicatorPC' is for a regular Windows box.
let indicatorElem = onMobile ? document.getElementById('indicator') : document.getElementById('indicatorPC');
let otherIndicatorElem = onMobile ? document.getElementById('indicatorPC') : document.getElementById('indicator');
//let indicatorElem = document.getElementById('indicator');
let indicatorM = 0; // for mobile and non-mobile
let lazySetUpMobileIndicator = JD.debounce(setUpMobileIndicator, 100);
let lazyMobileScroll = JD.debounce(scrollMobileIndicator, 500);
let lazyResetTopNavPosition = JD.debounce(resetTopNavPosition, 400);

let lazySetUpIndicator = JD.debounce(setUpIndicator, 100);
let lazyScroll = JD.debounce(scrollIndicator, 1); // was 500
//let arrowHeight = 18; // Needed for PC only.

otherIndicatorElem.style.display = 'none';

function initializeIndicatorHandling() {
	if (onMobile) // iPad only supported for now....
	{
	//console.log("WE ARE MOBILE.");
	window.addEventListener("load", lazySetUpMobileIndicator);
	window.addEventListener("resize", lazySetUpMobileIndicator);
	markerMainElement.addEventListener("scroll", scrollMobileIndicator);
	markerMainElement.addEventListener("touchend", lazyResetTopNavPosition);

	let tocElement = document.getElementById("scrollContentsList");
	if (tocElement !== null)
		{
		tocElement.addEventListener("touchend", lazyMobileScroll);
		tocElement.addEventListener("touchend", lazyResetTopNavPosition);
		}
	}
else
	{
	window.addEventListener("load", lazySetUpIndicator);
	window.addEventListener("resize", lazySetUpIndicator);
	
	markerMainElement.addEventListener("scroll", scrollIndicator);
	window.addEventListener("load", addHideIndicatorScrollListener);
	
	hideIt("search-button");
	hideIt("small-tip");
	hideIt("undo-button");
	hideIt("redo-button");
	}
}

initializeIndicatorHandling();

// Mobile, mainly set indicatorM. "M" as in y = Mx + b.
function setUpMobileIndicator() {
	if (!onMobile)
		{
		return;
		}

	let rect = markerMainElement.getBoundingClientRect();
	let yTop = rect.top;
	let yBottom = rect.bottom;
	let textViewableHeight = yBottom - yTop;
	let mainScrolllHeight = markerMainElement.scrollHeight;

	if (mainScrolllHeight > textViewableHeight)
		{
		let indicatorHeight = (textViewableHeight / mainScrolllHeight) * textViewableHeight;
		indicatorM =
				(textViewableHeight - indicatorHeight) / (mainScrolllHeight - textViewableHeight);

		if (indicatorHeight < 2.0)
			{
			indicatorHeight = 2.0;
			}
		if (indicatorElem !== null)
			{
			indicatorElem.style.height = indicatorHeight + "px";
			indicatorElem.style.right = "0.74%";
			}
		}

	lazyMobileScroll();
}

// Non-mobile, mainly set indicatorM. "M" as in y = Mx + b.
function setUpIndicator() {
	if (onMobile)
		{
		return;
		}
	
	if (usingCM)
		{
		setTimeout(function() {
			// CodeMirror can take some time to settle down.
			recalculateIndicatorM();
			}, 3000);
		setTimeout(function() {
				hideIndicator();
			}, 4000);

		}
	else
		{
		recalculateIndicatorM();
		setTimeout(function() {
					hideIndicator();
				}, 1000);
		}
	
	lazyScroll();
}

function recalculateIndicatorM() {
	if (onMobile)
		{
		return;
		}
	
	let rect = markerMainElement.getBoundingClientRect();
	let yTop = rect.top;
	let yBottom = rect.bottom;
	let textViewableHeight = yBottom - yTop;
	let viewWidth = rect.right - rect.left;
	let mainScrolllHeight = 0;
	let widthDifference = 0;
	let heightDifference = 0;
	let haveVerticalScroll = false;
	let haveHorizontalScroll = false;
	if (usingCM)
		{
		let scrollEl = myCodeMirror.getWrapperElement().querySelector('.CodeMirror-scroll');
		mainScrolllHeight = scrollEl.scrollHeight;
		widthDifference = myCodeMirror.getScrollerElement().offsetWidth - myCodeMirror.getScrollerElement().clientWidth;
		//widthDifference = myCodeMirror.getWrapperElement().offsetWidth - myCodeMirror.getScrollerElement().clientWidth;
		heightDifference = myCodeMirror.getWrapperElement().offsetHeight - myCodeMirror.getScrollerElement().clientHeight;
		if (scrollEl.scrollHeight > scrollEl.clientHeight)
			{
			haveVerticalScroll = true;
			}
		if (scrollEl.scrollWidth > scrollEl.clientWidth)
			{
			haveHorizontalScroll = true;
			}
		}
	else
		{
		mainScrolllHeight = markerMainElement.scrollHeight;
		widthDifference = viewWidth - markerMainElement.clientWidth;
		heightDifference = textViewableHeight - markerMainElement.clientHeight;
		haveVerticalScroll = (widthDifference > 2) ? true : false;
		haveHorizontalScroll = (heightDifference > 2) ? true : false;
		}
	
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

	// TEST ONLY
	//if (!usingCM)
	//	{
		arrowHeight = 0;
	//	}


	let usableTextHeight = textViewableHeight - arrowMultiplier * arrowHeight;
	
	if (mainScrolllHeight > usableTextHeight)
		{
		let indicatorHeight = usableTextHeight * (textViewableHeight/(mainScrolllHeight));

		// Show the indicator only if thumb is too small to reflect actual page size.
		if (indicatorHeight <= 20)
			{
			indicatorM =
					(usableTextHeight - indicatorHeight) / (mainScrolllHeight - textViewableHeight);
	
			if (indicatorHeight < 2.0)
				{
				indicatorHeight = 2.0;
				}

			if (indicatorElem !== null)
				{
				indicatorElem.style.height = indicatorHeight + "px";
				indicatorElem.style.right = "0.74%";
				}
			}
		else
			{
			indicatorM = 0;
			}
		}
	else
		{
		indicatorM = 0;
		}
}

function xrecalculateIndicatorM() {
	if (onMobile)
		{
		return;
		}
	
	let rect = markerMainElement.getBoundingClientRect();
	let yTop = rect.top;
	let yBottom = rect.bottom;
	let textViewableHeight = yBottom - yTop;
	let viewWidth = rect.right - rect.left;
	let mainScrolllHeight = 0;
	let widthDifference = 0;
	let heightDifference = 0;
	let haveVerticalScroll = false;
	let haveHorizontalScroll = false;
	if (usingCM)
		{
		let scrollEl = myCodeMirror.getWrapperElement().querySelector('.CodeMirror-scroll');
		mainScrolllHeight = scrollEl.scrollHeight;
		widthDifference = myCodeMirror.getScrollerElement().offsetWidth - myCodeMirror.getScrollerElement().clientWidth;
		//widthDifference = myCodeMirror.getWrapperElement().offsetWidth - myCodeMirror.getScrollerElement().clientWidth;
		heightDifference = myCodeMirror.getWrapperElement().offsetHeight - myCodeMirror.getScrollerElement().clientHeight;
		if (scrollEl.scrollHeight > scrollEl.clientHeight)
			{
			haveVerticalScroll = true;
			}
		if (scrollEl.scrollWidth > scrollEl.clientWidth)
			{
			haveHorizontalScroll = true;
			}
		}
	else
		{
		mainScrolllHeight = markerMainElement.scrollHeight;
		//widthDifference = viewWidth - markerMainElement.clientWidth;
		heightDifference = textViewableHeight - markerMainElement.clientHeight;
		//haveVerticalScroll = (widthDifference > 2) ? true : false;
		haveVerticalScroll = mainScrolllHeight > markerMainElement.clientHeight;
		widthDifference = haveVerticalScroll ? 18 : 0;
		haveHorizontalScroll = (heightDifference > 2) ? true : false;
		}
	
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

	let usableTextHeight = textViewableHeight - arrowMultiplier * arrowHeight;

	if (mainScrolllHeight > usableTextHeight)
		{
		let indicatorHeight = usableTextHeight * (textViewableHeight/(mainScrolllHeight));

		// Show the indicator only if thumb is too small to reflect actual page size.
		if (indicatorHeight <= 20)
			{
			indicatorM =
					(usableTextHeight - indicatorHeight) / (mainScrolllHeight - textViewableHeight);
	
			if (indicatorHeight < 2.0)
				{
				indicatorHeight = 2.0;
				}

			if (indicatorElem !== null)
				{
				indicatorElem.style.height = indicatorHeight + "px";
				indicatorElem.style.right = "0.74%";
				}
			}
		else
			{
			indicatorM = 0;
			}
		}
	else
		{
		indicatorM = 0;
		}
}

// Mobile, set indicatorElem.top
function scrollMobileIndicator() {
	if (!onMobile)
		{
		return;
		}

	if (indicatorM > 0)
		{
		let mainScrollY = markerMainElement.scrollTop;
		let rect = markerMainElement.getBoundingClientRect();
		let yTop = rect.top;
		let newThumbTop = indicatorM * mainScrollY + yTop;
		if (indicatorElem !== null)
			{
			indicatorElem.style.top = newThumbTop + "px";
			indicatorElem.style.right = "0.74%";
			}
		}
}

// Non-mobile, set indicatorElem.style.top
function scrollIndicator() {
	if (onMobile)
		{
		return;
		}

	// Sometimes indicatorM is incorrectly set non-zero. I can't trace where
	// that's happenining, but a recalc here which cures the problem
	// and I say again this problem is completely untraceable after
	// a day of looking. Fortunately this doesn't interfere with scrolling
	// when the precision yellow indicator is wanted in a large file.
	if (indicatorM !== 0)
		{
		recalculateIndicatorM();
		}

	if (indicatorM > 0)
		{
		if (indicatorElem !== null)
			{
			indicatorElem.style.display = 'block';
			}
		
		let mainScrollY = 0
		if (usingCM)
			{
			let scrollEl = myCodeMirror.getWrapperElement().querySelector('.CodeMirror-scroll');
			mainScrollY = scrollEl.scrollTop;
			}
		else
			{
			mainScrollY = markerMainElement.scrollTop;
			}

		let rect = markerMainElement.getBoundingClientRect();
		let yTop = rect.top;
		// arrowHeight is no more in modern browser ffs.
		let newThumbTop = indicatorM * mainScrollY + yTop;
		// if (usingCM)
		// 	{
		// 	newThumbTop += 18;
		// 	}
		//let newThumbTop = indicatorM * mainScrollY + yTop + arrowHeight;
		if (indicatorElem !== null)
			{
			indicatorElem.style.top = newThumbTop + "px";
			indicatorElem.style.right = "0.74%";
			}
		}

	// Sometimes the lines change, reset indicatorM.
	recalculateIndicatorM();
}

// Add a scroll listener that hides the 'indicatorPC' box after a few seconds.
let isScrollingIndicator = null;
function addHideIndicatorScrollListener() {
	let el = document.getElementById(cmTextHolderName);	
	if (el !== null)
		{
		el.addEventListener("scroll", function() {
			// Clear our timeout throughout the scroll
			window.clearTimeout( isScrollingIndicator );
	
			// Set a timeout to run after scrolling ends
			isScrollingIndicator = setTimeout(function() {
				// Run the callback
				hideIndicator();
			}, 3000);
			});
		}
}

function hideIndicator() {
	if (indicatorElem !== null)
		{
		indicatorElem.style.display = 'none';
		}
}
