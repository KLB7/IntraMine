// newFileButton.js: for the "New..." button on the Files page,
// especially the directory/filename picker.

// Signal to saveAsButton.js that we're doing a New, not a Save As
let doNewFile = false;

function showNewFile(newFilePath) {
	editOpen(newFilePath);
}

function makeNewFile() {
	doNewFile = true;
	showSaveAsFilePicker();
	//showNewFilePicker();
}


let el = document.getElementById("new-button");
if (el !== null)
	{
	el.addEventListener('click', makeNewFile, false);
	}
