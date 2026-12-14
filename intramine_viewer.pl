# intramine_viewer.pl: use CodeMirror to display most code files,
# with custom display (code below) for txt, Perl, md, and pod.
# Pdf and docx also have basic viewers.
# All code and text files have FLASH links, and image hovers, and glossary popups, and Go2.
# Text files (.txt) are given the full Gloss (like Markdown) treatment with
# headings, lists, tables, autolinks, image hovers, special characters,
# horizontal rules and a table of contents on the left.
# Files with tables of contents: txt, pl, pm, pod, C(++), js, css, go,
# and many others supported by ctags such as PHP, Ruby - see libs/toc_local.pm and ex_ctags.pm.
# This is not a "top" server, meaning it doesn't have an entry in IntraMine's top navigation bar.
# Typically it's called by click on a link in Search page results, the Files page lists,
# or a link in a view provided by this Viewer or the Editor service.
#
# See also Documentation/Viewer.html.
#

# perl C:\perlprogs\IntraMine\intramine_viewer.pl

use strict;
use warnings;
use utf8;
use FileHandle;
use Encode;
use Encode::Guess;
use HTML::Entities;
#use URI::Escape;
use URI::Escape qw(uri_unescape);
use Text::Tabs;
$tabstop = 4;
#use Syntax::Highlight::Perl::Improved ':BASIC'; # ':BASIC' or ':FULL' - FULL doesn't seem to do much
use Time::HiRes qw (time gettimeofday);
use Win32::Process 'STILL_ACTIVE';    # for calling Universal ctags.exe etc
use JSON::MaybeXS qw(encode_json);
use Text::Markdown::Hoedown;
#use Text::MultiMarkdown;              # for .md files
use Win32;
use Time::HiRes qw(usleep);
use Path::Tiny  qw(path);
use Pod::Simple::HTML;
use Cwd qw();
use lib path($0)->absolute->parent->child('libs')->stringify;
use common;
use swarmserver;
use win_wide_filepaths;
use win_user32_local;
use docx2txt;
use ext;                       # for ext.pm#IsTextExtensionNoPeriod() etc.
use html2gloss;
use toc_local;
use gloss;                     # Just for footnotes
use reverse_filepaths_lite;    # Also just for footnotes
use preserve_sups;
Encode::Guess->add_suspects(qw/iso-8859-1/);

binmode(STDOUT, ":encoding(UTF-8)");
Win32::SetConsoleCP(65001);

$| = 1;

# Some ASCII values, used in AddInternalLinksToPerlLine(). Obsolete..
my $ORD_a = ord('a');
my $ORD_z = ord('z');
my $ORD_A = ord('A');
my $ORD_Z = ord('Z');
my $ORD_0 = ord('0');
my $ORD_9 = ord('9');

# Circled letters, used in tables of contents.
my $C_icon = '<span class="circle_green">C</span>';    # Class
my $S_icon = '<span class="circle_green">S</span>';    # Struct
my $M_icon = '<span class="circle_green">M</span>';    # Module
my $T_icon = '<span class="circle_blue">T</span>';     # Type
my $D_icon = '<span class="circle_blue">D</span>';     # Data
my $m_icon = '<span class="circle_red">m</span>';      # method
my $f_icon = '<span class="circle_red">f</span>';      # function
my $s_icon = '<span class="circle_red">s</span>';      # subroutine

my %VideMimeTypeForExtension;
$VideMimeTypeForExtension{'mp4'}  = 'video/mp4';
$VideMimeTypeForExtension{'m4v'}  = 'video/MP4V-ES';
$VideMimeTypeForExtension{'webm'} = 'video/webm';
$VideMimeTypeForExtension{'3gp'}  = 'video/3gpp';
$VideMimeTypeForExtension{'mkv'}  = 'video/x-matroska';
$VideMimeTypeForExtension{'avi'}  = 'video/x-msvideo';
$VideMimeTypeForExtension{'mpeg'} = 'video/mpeg';
$VideMimeTypeForExtension{'ogv'}  = 'video/ogg';
$VideMimeTypeForExtension{'ts'}   = 'video/mp2t';
$VideMimeTypeForExtension{'3g2'}  = 'video/3gpp2';
$VideMimeTypeForExtension{'ogg'}  = 'application/ogg';

my $MaxBlockQuoteNumber = 5;    # max block quote indent level: see non_cm_text.css#br

my $PAGENAME    = '';
my $SHORTNAME   = '';
my $server_port = '';
my $port_listen = '';
SSInitialize(\$PAGENAME, \$SHORTNAME, \$server_port, \$port_listen);

# A unique integer ID 1..up is assigned to each browser page displayed.
my $UniqueBrowserID = 0;

# Standard directory paths.
my $CSS_DIR           = FullDirectoryPath('CSS_DIR');
my $JS_DIR            = FullDirectoryPath('JS_DIR');
my $IMAGES_DIR        = FullDirectoryPath('IMAGES_DIR');
my $COMMON_IMAGES_DIR = CVal('COMMON_IMAGES_DIR');
# Editing permissions.
my $UseAppForLocalEditing  = CVal('USE_APP_FOR_EDITING');
my $UseAppForRemoteEditing = CVal('USE_APP_FOR_REMOTE_EDITING');
my $AllowLocalEditing      = CVal('ALLOW_LOCAL_EDITING');
my $AllowRemoteEditing     = CVal('ALLOW_REMOTE_EDITING');

# Just a whimsy - for contents.txt files that start with CONTENTS, try to make it look
# like an old-fashioned "special" table of contents. Initialized here.
InitSpecialIndexFileHandling();

my $kLOGMESSAGES     = 0;    # 1 == Log Output() messages
my $kDISPLAYMESSAGES = 0;    # 1 == print messages from Output() to console window
# Log is at logs/IntraMine/$SHORTNAME $port_listen datestamp.txt in the IntraMine folder.
# Use the Output() sub for routine log/print.
StartNewLog($kLOGMESSAGES, $kDISPLAYMESSAGES);

my $GLOSSARYFILENAME = lc(CVal('GLOSSARYFILENAME'));    # default glossary_master.txt

# For ATX-style headings that start with a '#', optionally require blank line before
# (which is the default).
my $HashHeadingRequireBlankBefore = CVal("HASH_HEADING_NEEDS_BLANK_BEFORE");

#InitPerlSyntaxHighlighter(); - Not needed, CodeMirror is now used for Perl display.

# MathJax: optional use in .txt or .md/.markdown.
my $UseMathJaxInTxt = CVal('USE_MATHJAX_IN_TXT');
$UseMathJaxInTxt = ($UseMathJaxInTxt eq '1') ? 1 : 0;
my $UseMathJaxInMarkdown = CVal('USE_MATHJAX_IN_MARKDOWN');
$UseMathJaxInMarkdown = ($UseMathJaxInMarkdown eq '1') ? 1 : 0;

# "Raw" HTML: by default IntraMine's Viewer and Glosser require a '!' at the
# beginning of a line that starts a raw HTML block. This setting is in
# intramine_config_10.txt, called REQUIRE_BANG_TO_START_HTML. Setting it
# to 0 will make IntraMine's raw HTML handling compliant with GFM, and
# raw HTML tags such as <div> will be recognized when placed flush left.
my $RequireBangForHTML = CVal('REQUIRE_BANG_TO_START_HTML');

my $LogDir    = FullDirectoryPath('LogDir');
my $ctags_dir = CVal('CTAGS_DIR');
InitTocLocal($LogDir . 'temp/tempctags',
	$port_listen, $LogDir, $ctags_dir, $HashHeadingRequireBlankBefore);
#InitCtags($LogDir . 'temp/tempctags');

Output("Starting $SHORTNAME on port $port_listen\n\n");

# my %ThemeIsDark; # $ThemeIsDark{'theme'} = 1 if bkg is dark, 0 if light.
InitThemeIsDark();

# This service has no default action. For file display either 'href=path'
# or the more RESTful '.../file/path' can be used. See eg intramine_search.js#viewerOpenAnchor()
# (a call to that is inserted by elasticsearcher.pm#FormatHitResults() among others).
my %RequestAction;
$RequestAction{'signal'} = \&HandleBroadcastRequest;    # signal=reindex...
$RequestAction{'href'}   = \&FullFile;                  # Open file, href = anything
$RequestAction{'/file/'} = \&FullFile; # RESTful alternative, /file/is followed by file path in $obj
$RequestAction{'req|loadfile'}        = \&LoadTheFile;                  # req=loadfile
$RequestAction{'req|reloadnoncmfile'} = \&ReloadTocAndContentsNonCM;    # req=reloadnoncmfile
$RequestAction{'req|reloadCMTOC'}     = \&ReloadCMTOC;                  # req=reloadCMTOC
$RequestAction{'req|reloadDiffs'}     = \&ReloadDiffs;                  # req=reloadDiffs
$RequestAction{'req|openDirectory'}   = \&OpenDirectory;                # req=openDirectory
# The following two callbacks are needed if any css/js files
# are passed to GetStandardPageLoader() in the first argument. Not needed here.
$RequestAction{'req|css'} = \&GetRequestedFile;    # req=css  see swarmserver.pm#GetRequestedFile()
$RequestAction{'req|js'}  = \&GetRequestedFile;    # req=js
$RequestAction{'req|timestamp'} = \&GetTimeStamp;    # req=timestamp
#$RequestAction{'req|uniqueid'}  = \&UniqueBrowserID;    # req=uniqueid
# Testing
$RequestAction{'/test/'} = \&SelfTest;    # Ask this server to test itself.
# Not needed, done in swarmserver: $RequestAction{'req|id'} = \&Identify; # req=id

# For calling the Linker to supply FLASH links etc. See AddFlashLinksToFootnote below.
my %LinkerArguments;
$LinkerArguments{'FIRST_LINE_NUM'} = "1";
$LinkerArguments{'LAST_LINE_NUM'}  = "1";
$LinkerArguments{'SHOULD_INLINE'}  = "1";

# FLASH link handling for footnotes and footnote popups (see GlossedFootnote
# and GlossedPopupForFootnote below). reverse_filepaths_lite.pm provides
# minimal full path handling.
my $FileWatcherDir       = CVal('FILEWATCHERDIRECTORY');
my $fullFilePathListPath = $FileWatcherDir . CVal('FULL_PATH_LIST_NAME');    # .../fullpaths.out
my $filePathCount        = InitLiteFullPathList($fullFilePathListPath);

MainLoop(\%RequestAction);

################### subs

# A browser view of a file. Text md etc, source (226 extensions currently), PDF, HTML, Word.
# Most views are created using CodeMirror.
# pl, pm, pod, txt, log, bat, cgi, and t extensions have "custom" views generated below, rather
# than using CodeMirror.
# A serious attempt has been made to give CodeMirror and custom views the same capabilities,
# even though the two approaches differ greatly. The difference is due mainly to the use by
# CodeMirror of "overlays" for anything custom - so for example, a link or highlight in a
# CodeMirror view needs an overlay marker to put the link or highlight "on top" of the text.
# See eg https://codemirror.net/doc/manual.html#markText.
# In the custom views, the link is inserted directly into the displayed HTML.
# Because creating overlay markers for all links in a large file is moderately expensive,
# the markers are created on demand, when new lines are scrolled into view.
# The real work is done by GetContentBasedOnExtension() below.
# 2020-02-28 15_55_57-reverse_filepaths.pm.png
sub FullFile {
	my ($obj, $formH, $peeraddress) = @_;
	my $theBody              = FullFileTemplate();
	my $t1                   = time;
	my $fileServerPort       = $port_listen;
	my $usingRESTfulApproach = 0;

	$formH->{'FULLPATH'} = '';
	# Accept argument based 'href=filepath' in $formH or more RESTful /file/path in $obj.
	if (!defined($formH->{'href'}))
		{
		$usingRESTfulApproach = 1;
		if ($obj =~ m!$SHORTNAME/file/([^\?]+)!)
			{
			my $path = $1;
			$path =~ s!/$!!;
			$formH->{'FULLPATH'} = $path;
			}
		}

	if (defined($formH->{'href'}))
		{
		$formH->{'FULLPATH'} = $formH->{'href'};
		}

	my $filePath = $formH->{'FULLPATH'};

	# Revision (temporarily at least), return '' if file does not exist. This leads to an ugly
	# 404 generated by the browser, but it's all I've got at the moment. The problem is with
	# JS-generated paths such as
	# C:/perlprogs/mine/test/mode/clike/clike.js
	# which is a blend of eg C:\perlprogs\mine\test\googlesuggest.cpp (the main file)
	# and mode/clike/clike.js (a CodeMirror subfolder). Since the JS-generated path looks like
	# and could in fact be a real path, we have to reject it if the file is not found.
	# The rub there is that if C:/perlprogs/mine/test/mode/clike/clike.js does in fact
	# exist then the load is toast, the wrong clike.js will be loaded. This problem happens
	# only for RESTful URLs, arg-based is fine.
	if ($usingRESTfulApproach && FileOrDirExistsWide($filePath) != 1)
		{
		# TEST ONLY codathon
		print("Could not find |$filePath|!\n");
		return ('');
		}

	my $title      = $filePath . ' NOT RETRIEVED!';
	my $serverAddr = ServerAddress();

	my $clientIsRemote = 0;
	# If client is on the server then peeraddress can be either 127.0.0.1 or $serverAddr:
	# if client is NOT on the server then peeraddress is not 127.0.0.1 and differs from $serverAddr.
	if (   $peeraddress ne '127.0.0.1'
		&& $peeraddress ne $serverAddr)    #if ($peeraddress ne $serverAddr)
										   #if ($peeraddress ne '127.0.0.1')
		{
		$clientIsRemote = 1;
		}


	my $allowEditing =
		(($clientIsRemote && $AllowRemoteEditing) || (!$clientIsRemote && $AllowLocalEditing));
	my $useAppForEditing = 0;
	if ($allowEditing)
		{
		$useAppForEditing = (($clientIsRemote && $UseAppForRemoteEditing)
				|| (!$clientIsRemote && $UseAppForLocalEditing));
		}

	# Editing can be done with IntraMine's Editor, or with your preferred text editor.
	# See intramine_config.txt "ALLOW_LOCAL_EDITING" et seq for some notes on setting up
	# local editing (on the IntraMine box) and remote editing. You can use IntraMine or your
	# preferred app locally or remotely, or disable editing for either.
	my $amRemoteValue      = $clientIsRemote     ? 'true' : 'false';
	my $tfAllowEditing     = ($allowEditing)     ? 'true' : 'false';
	my $tfUseAppForEditing = ($useAppForEditing) ? 'true' : 'false';
	my $host               = $serverAddr;
	my $port               = $port_listen;
	my $fileContents       = '<p>Read error!</p>';
	my $meta               = "";
	my $customCSS          = '';
	my $textTableCSS       = '';
	# For let cmTextHolderName = 'XCMTEXTHOLDERNAMEX'; -- can also  be 'scrollTextRightOfContents'
	my $textHolderName = 'scrollText';
	my $usingCM        = 'true';         # for XUSING_CMX etc (using CodeMirror)

	my $encPath = $filePath;
	$encPath = &HTML::Entities::encode($encPath);

	# Trying to phase out $ctrlSPath. Not done yet.
	my $ctrlSPath = $filePath;

	$LinkerArguments{'REMOTE_VALUE'}     = $clientIsRemote;
	$LinkerArguments{'ALLOW_EDIT_VALUE'} = $tfAllowEditing;
	$LinkerArguments{'USE_APP_VALUE'}    = $useAppForEditing;
	$LinkerArguments{'PEER_ADDRESS'}     = $peeraddress;
	$LinkerArguments{'THE_PATH'}         = uri_escape_utf8($filePath);


	my $topNav = TopNav($PAGENAME);
	$theBody =~ s!XTOPNAVX!$topNav!;

	# .txt only, pick up whether MathJax is present and MathJax JS should be included.
	my $shouldUseMathJax = 0;

	# Also pick up whether Mermaid is present and its JS should be included.
	my $includeMermaid = 0;

	my $exists = FileOrDirExistsWide($filePath);
	if ($exists == 1)
		{
		$title = $filePath;

		$ctrlSPath = encode_utf8($ctrlSPath);
		$ctrlSPath =~ s!%!%25!g;
		$ctrlSPath =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/eg;

		# Set the selected CodeMirror theme.
		my $theme = CVal('THEME');
		if ($theme eq '')
			{
			$theme = 'default';
			}
		$theBody =~ s!XTHEMEX!$theme!;

		my $themeIsDarkVal = 'false';
		if (ThemeHasDarkBackground($theme))
			{
			$themeIsDarkVal = 'true';
			}
		$theBody =~ s!_THEME_IS_DARK!$themeIsDarkVal!;

		# Added Feb 2024, if it's a video throw it up in a new browser tab.
		if (EndsWithVideoExtension($filePath))
			{
			ShowVideo($obj, $formH, $peeraddress, $clientIsRemote);
			return ("1");
			}

		# Clear out the  array for JavaScript holding git diff changed lines.
		InitDiffChangedLinesForJSAndFootnoteTracking();

		# Categories: see GetContentBasedOnExtension() below. Here we handle HTML.
		# 1.1
		# If a local HTML file has been requested, skip the TopNav() etc and just return page as-is.
		# DEFAULTDIR is needed for serving up css and js files associated with page, when url for
		# the resource starts with "./".
		# This is the "view" for HTML: "edit" shows the raw HTML as text.
		if ($filePath =~ m!\.html?$!i)
			{
			GetHTML($formH, $peeraddress, \$fileContents);
			# $meta  not needed.
			my $dir = lc(DirectoryFromPathTS($filePath));
			$formH->{'DEFAULTDIR'} = $dir;
			return ($fileContents);

			}
		else    # all other categories of extension
			{
			GetContentBasedOnExtension(
				$formH,             $peeraddress,   $filePath,        $clientIsRemote,
				$allowEditing,      \$fileContents, \$usingCM,        \$meta,
				\$textTableCSS,     \$customCSS,    \$textHolderName, $theme,
				\$shouldUseMathJax, \$includeMermaid
			);
			}
		}
	else
		{
		# Fail, use text JS and CSS for the 404 display.
		$usingCM   = 'false';
		$customCSS = '<link rel="stylesheet" type="text/css" href="non_cm_text.css" />';
		}

	# Remove scrollAdjustedHeight if it's an image.
	# And take out the toggle button.
	if ($filePath =~ m!\.(png|gif|jpe?g|ico|webp)$!i)
		{
		$theBody =~ s! id='scrollAdjustedHeight'!!;
		$theBody =~ s!XTOGGLEPOSACTIONX!!;
		}

	# Insert the HTML to load various JavaScript and CSS files as needed. Plus the "meta" line.
	$theBody =~ s!XMETA_CHARSETX!$meta!;
	$theBody =~ s!XCSSX!$customCSS!;
	$theBody =~ s!XTEXTTABLECSSX!$textTableCSS!;
	my $customJS = ($usingCM eq 'true') ? CodeMirrorJS() : NonCodeMirrorJS();

	my $useMathJaxValue = 'false';
	my $useMermaidValue = 'false';
	# Add lolight JS for .txt files only. MathJax for txt and md.
	if ($filePath =~ m!\.txt$! || $filePath =~ m!\.(md|markdown)!)
		{
		if ($filePath =~ m!\.txt$!)
			{
			$customJS .= "\n" . '<script src="lolight-1.4.0.min.js"></script>';
			if ($shouldUseMathJax)
				{
				$useMathJaxValue = 'true';
				# $customJS .=
				# 	"\n<script>MathJax = {tex: {inlineMath: {'[+]': [['$', '$']]}}};</script>\n";
				# $customJS .= "\n"
				# 	. '<script id="MathJax-script" async src="https://cdn.jsdelivr.net/npm/mathjax@4/tex-chtml.js"></script>'
				# 	. "\n";
				$customJS .= "\n"
					. '<script>window.MathJax = {options: {enableMenu: false}};</script>' . "\n"
					. '<script id="MathJax-script" async src="https://cdn.jsdelivr.net/npm/mathjax@4/tex-mml-chtml.js"></script>'
					. "\n";
				}

			# Do Mermaid diagrams if any are present in the body text.
			if ($includeMermaid)
				{
				$useMermaidValue = 'true';

				$customJS .= "\n" . '<script type="module">
			import mermaid from "https://cdn.jsdelivr.net/npm/mermaid@12/dist/mermaid.esm.min.mjs";
			window.mermaid = mermaid;

			mermaid.initialize({ 
				startOnLoad: false,
				logLevel: "error", // Silences non-critical warnings
				securityLevel: "loose" // Vital if your content has any HTML tags or specific text markers
			});

			document.addEventListener("DOMContentLoaded", delayedCallMermaid);
			async function delayedCallMermaid() {
			setTimeout(callMermaid, 500);
			}

			async function callMermaid() {
	const elements = document.querySelectorAll(".mermaid");

	const renderPromises = Array.from(elements).map(async (el, index) => {
		let graphDefinition = el.textContent
			.replace(/&gt;/g, ">")
			.replace(/&lt;/g, "<")
			.trim();
		const id = `mermaid-diagram-${index}`;
		try {
			const { svg } = await mermaid.render(id, graphDefinition);
			el.innerHTML = svg;
		} catch (error) {
			if (mermaid.parseError) {
				try { mermaid.parseError(); } catch (_) { }
			}
		}
	});

	await Promise.all(renderPromises);
	window.delayedCallMermaid = delayedCallMermaid;
	setTimeout(doFootnoteMermaidDiagrams, 300);
}			</script>' . "\n";


				}

			}

		if ($UseMathJaxInMarkdown && $filePath =~ m!\.(md|markdown)!)
			{
			$customJS .= "\n"
				. '<script id="MathJax-script" async src="https://cdn.jsdelivr.net/npm/mathjax@4/tex-mml-chtml.js"></script>'
				. "\n";
			}
		}

	$theBody =~ s!XUSINGMATHJAXX!$useMathJaxValue!;
	$theBody =~ s!XUSINGMERMAIDX!$useMermaidValue!;

	# User custom JS, for .txt and Markdown files.
	if ($filePath =~ m!\.(txt|log|bat)$!i)
		{
		$customJS .= OptionalCustomJSforGloss();
		# Set any diff changed array for.txt
		my $diffLineString = JsDiffChangedLinesEntry();
		if ($diffLineString ne "")
			{
			$theBody =~
s!XCHANGEDARRAYX!<script>let textDiffChangedLines = \[$diffLineString\];\n</script>!;
			}
		else
			{
			$theBody =~ s!XCHANGEDARRAYX!<script>let textDiffChangedLines = \[\];\n</script>!;
			}
		}
	elsif ($filePath =~ m!\.(md|mkd|markdown)$!i)
		{
		$customJS .= OptionalCustomJSforMarkdown();
		$theBody =~ s!XCHANGEDARRAYX!<script>let textDiffChangedLines = \[\];\n</script>!;
		}
	else
		{
		$theBody =~ s!XCHANGEDARRAYX!<script>let textDiffChangedLines = \[\];\n</script>!;
		}

	$theBody =~ s!XJAVASCRIPTX!$customJS!;

	# Full path is unhelpful in the <title>, trim down to just file name.
	my $fileName = FileNameFromPath($title);
	$fileName = &HTML::Entities::encode($fileName);
	$theBody =~ s!XTITLEX!$fileName!;

	# Make a copy of title, just for console display.
	my $consoleDisplayedTitle = $title;

	# Flip the slashes for file path in XTITLEHEADERX at top of the page, for easier
	# copy/paste into notepad++ etc.
	$title =~ s!/!\\!g;
	$title = &HTML::Entities::encode($title);

	# Grab mod date and file size.
	my $modDate     = GetFileModTimeWide($filePath);
	my $size        = GetFileSizeWide($filePath);
	my $sizeDateStr = DateSizeString($modDate, $size);

	# Fill in the placeholders in the HTML template for title etc. And give values to
	# JS variables. See FullFileTemplate() just below.
	#$theBody =~ s!XTITLEHEADERX!$title!;
	my $titleDisplay = TitleDisplay($title, $fileName);
	$theBody =~ s!XTITLEHEADERX!$titleDisplay!;

	$theBody =~ s!XDATEANDSIZEX!$sizeDateStr!;

	# Use $ctrlSPath for $filePath beyond this point.
	# Why? It works. Otherwise (non-ASCII) Unicode is messed up.
	$filePath = $encPath;

	$theBody =~ s!XPATHX!$ctrlSPath!g;
	$theBody =~ s!XENCODEDPATHX!$ctrlSPath!g;

	$theBody =~ s!_FILE_MOD_DATE!$modDate!;
	my ($seconds, $microseconds) = gettimeofday();
	my $ms = int(($seconds * 1000) + ($microseconds / 1000));
	$theBody =~ s!XLOADTIMEX!$ms!;


	$theBody =~ s!XUSING_CMX!$usingCM!;
	$theBody =~ s!XCMTEXTHOLDERNAMEX!$textHolderName!g;

	my $findTip = '';    #"(Unshift for lower case)"; I have forgotten why I did that
	$theBody =~ s!XMESSAGE_X!$findTip!;

	$theBody =~ s!XTHEPORTX!$port!g;
	$theBody =~ s!XPEERADDRESSX!$peeraddress!g;
	$theBody =~ s!XCLIENT_IP_ADDRESSX!$peeraddress!;

	my $viewerShortName = CVal('VIEWERSHORTNAME');
	my $openerShortName = CVal('OPENERSHORTNAME');
	my $editorShortName = CVal('EDITORSHORTNAME');
	my $linkerShortName = CVal('LINKERSHORTNAME');
	my $filesShortName  = CVal('FILESSHORTNAME');
	my $videoShortName  = CVal('VIDEOSHORTNAME');
	$theBody =~ s!XVIEWERSHORTNAMEX!$viewerShortName!;
	$theBody =~ s!XOPENERSHORTNAMEX!$openerShortName!;
	$theBody =~ s!XEDITORSHORTNAMEX!$editorShortName!;
	$theBody =~ s!XLINKERSHORTNAMEX!$linkerShortName!;
	$theBody =~ s!XFILESSHORTNAMEX!$filesShortName!;
	$theBody =~ s!XVIDEOSHORTNAMEX!$videoShortName!;

	$theBody =~ s!XWEAREREMOTEX!$amRemoteValue!;
	$theBody =~ s!XALLOW_EDITINGX!$tfAllowEditing!;
	$theBody =~ s!XUSE_APP_FOR_EDITINGX!$tfUseAppForEditing!;
	my $dtime = DoubleClickTime();
	$theBody =~ s!XDOUBLECLICKTIMEX!$dtime!;

	# Display popup for the specifics of git diff HEAD at line where the gutter is clicked.
	#$theBody =~ s!XDIFF_SPECIFICS_POPUPX!!;
	my $diffSpecificsPopup = DiffSpecificsPopup();
	$theBody =~ s!XDIFF_SPECIFICS_POPUPX!$diffSpecificsPopup!;


	# Put in an "Edit" button for files that can be edited (if editing is allowed).
	# "Edit" can invoke IntraMine's Editor or your preferred editor.
	my $editAction = EditButton($host, $filePath, $clientIsRemote, $allowEditing);
	$theBody =~ s!XEDITACTIONX!$editAction!;

	# Add Search/Find.
	my $search =
		"<input id=\"search-button\" class=\"submit-button\" type=\"submit\" value=\"Find\" />";
	#$theBody =~ s!XSEARCHX!$search!;
	# Rev, Find isn't that useful and the browser has a built-in Find.
	$theBody =~ s!XSEARCHX!!;

	# Add a Hide diffs / Show diffs button, if we can show diffs
	# (displays without line numbers can't show diffs).
	my $diffsButton = '';
	if ($filePath =~ m!\.(txt|log|bat)$!i || $usingCM)
		{
		$diffsButton = ShowHideDiffsButton();
		}
	$theBody =~ s!XTOGGLE_DIFFSX!$diffsButton!;

	# Detect any searchItems passed along for hilighting. If there are any, add a
	# "Hide/Show Initial Hits" button at top of page.
	my $searchItems = defined($formH->{'searchItems'}) ? $formH->{'searchItems'} : '';
	my ($highlightItems, $toggleHitsButton) = InitialHighlightItems($formH, $usingCM, $searchItems);
	$theBody =~ s!XHIGHLIGHTITEMSX!$highlightItems!;
	$theBody =~ s!XINITIALHITSACTIONX!$toggleHitsButton!;
	my $togglePositionButton = '';
	# Markdown Toggle won't work because there are no line numbers.
	if ($filePath !~ m!\.(md|mkd|markdown)$!i)
		{
		$togglePositionButton = PositionToggle();
		}
	$theBody =~ s!XTOGGLEPOSACTIONX!$togglePositionButton!;

	my $inlineHoverButton = InlineHoverButton($filePath);
	$theBody =~ s!XHOVERINLINEX!$inlineHoverButton!;

	# Hilight class for table of contents selected element - see also non_cm_test.css
	# and cm_viewer.css.
	$theBody =~ s!XSELECTEDTOCIDX!tocitup!;

	# .txt files, put in mono or proportional font, '' otherwise. Needs work.
	# XXXTEXT___FONTXXX
	# my $textFontCssFile = '';
	# if ($fileName =~ m!\.(txt|log|bat)$!i)
	# 	{
	# 	my $useProportional = 1;
	# 	if ($useProportional)
	# 		{
	# 		$textFontCssFile = '<link rel="stylesheet" type="text/css" href="txt_font_prop.css" />';
	# 		}
	# 	else
	# 		{
	# 		$textFontCssFile = '<link rel="stylesheet" type="text/css" href="txt_font_mono.css" />';
	# 		}
	# 	}
	# # else leave empty
	# $theBody =~ s!XXXTEXT___FONTXXX!$textFontCssFile!;

	# Unique id, used to help determine whether to reload the page.
	my $browserID = '';
	if (defined($formH->{'id'}))
		{
		$browserID = $formH->{'id'};
		}
	else
		{
		$browserID = UniqueBrowserID();    # Assigned int 1..up
		}
	$theBody =~ s!XUNIQUE_BROWSER_IDX!$browserID!;

	# Put in main IP, main port, our short name for JavaScript.
	PutPortsAndShortnameAtEndOfBody(\$theBody);   # swarmserver.pm#PutPortsAndShortnameAtEndOfBody()

	# Keep this last, else a casual mention of XTITLEX etc in the file contents
	# could get replaced by one of the above substitutions.
	$theBody =~ s!XFILECONTENTSX!$fileContents!;

	my $elapsed     = time - $t1;
	my $ruffElapsed = substr($elapsed, 0, 6);
	#Output("Full File load time for $consoleDisplayedTitle: $ruffElapsed seconds\n");

	# TEST ONLY display load time.
	#print("Full File load time for $consoleDisplayedTitle: $ruffElapsed seconds\n");

	ReportActivity($SHORTNAME);

	return $theBody;
}

# HTML "skeleton" for the view. Placeholders (all caps with underscores) are filled in
# above in FullFile().
sub FullFileTemplate {
	my $theBody = <<'FINIS';
<!doctype html>
<html lang="en">
<head>
<meta name="apple-mobile-web-app-capable" content="yes" />
<meta name="apple-touch-fullscreen" content="yes" />
<meta name="google" content="notranslate">
XMETA_CHARSETX
<!-- <meta http-equiv="content-type" content="text/plain; charset=utf-8"> -->
<title>XTITLEX</title>
<link rel="stylesheet" type="text/css" href="main.css" />
<link rel="stylesheet" type="text/css" href="forms.css" />
XCSSX
XTEXTTABLECSSX
<link rel="stylesheet" type="text/css" href="tooltip.css" />
<link rel="stylesheet" type="text/css" href="dragTOC.css" />
<link rel="stylesheet" type="text/css" href="hide_contents.css" />
<link rel="stylesheet" type="text/css" href="showDiffDetails.css" />
</head>
<body>
<!-- added for touch scrolling, an indicator -->
<div id="indicator"></div> <!-- iPad -->
<div id="indicatorPC"></div>
XTOPNAVX
<div id="title-block">
XTITLEHEADERX<br /><span id="viewEditDateSize">XDATEANDSIZEX</span>
</div>
<div id="button-block">
XEDITACTIONX XINITIALHITSACTIONX XTOGGLEPOSACTIONX XSEARCHX XTOGGLE_DIFFSX XHOVERINLINEX<span id="editor_error">&nbsp;</span> <span id='small-tip'>XMESSAGE_X</span>
</div>
<hr id="rule_above_editor" />
<div id='scrollAdjustedHeight'>
XFILECONTENTSX
</div>
XDIFF_SPECIFICS_POPUPX
<script>
let weAreRemote = XWEAREREMOTEX;
let allowEditing = XALLOW_EDITINGX;
let useAppForEditing = XUSE_APP_FOR_EDITINGX;
let thePath = 'XPATHX';
let theEncodedPath = 'XENCODEDPATHX';
let fileModTime = '_FILE_MOD_DATE';
let previousChangeTimeMsecs = 'XLOADTIMEX';
let usingCM = XUSING_CMX;
let cmTextHolderName = 'XCMTEXTHOLDERNAMEX';
let specialTextHolderName = 'specialScrollTextRightOfContents';
let clientIPAddress = 'XCLIENT_IP_ADDRESSX'; 	// ip address of client (dup, for Editing only)
let ourServerPort = 'XTHEPORTX';
let viewerShortName = 'XVIEWERSHORTNAMEX';
let openerShortName = 'XOPENERSHORTNAMEX';
let editorShortName = 'XEDITORSHORTNAMEX';
let linkerShortName = 'XLINKERSHORTNAMEX';
let filesShortName = 'XFILESSHORTNAMEX';
let videoShortName = 'XVIDEOSHORTNAMEX';
let peeraddress = 'XPEERADDRESSX';	// ip address of client
let errorID = "editor_error";
let highlightItems = [XHIGHLIGHTITEMSX];
let b64ToggleImage = '';
let selectedTocId = 'XSELECTEDTOCIDX';
let doubleClickTime = XDOUBLECLICKTIMEX;
let selectedTheme = 'XTHEMEX';
let themeIsDark = _THEME_IS_DARK;
let weAreEditing = false; // Don't adjust user selection if editing - we are not editing here.
let arrowHeight = 18;
let uniqueBrowserID = 'XUNIQUE_BROWSER_IDX';
let usingMathJax = XUSINGMATHJAXX;
let usingMermaid = XUSINGMERMAIDX;
</script>
<script>
	// Call fn when ready.
	function ready(fn) {
	  if (document.readyState != 'loading'){
	    fn();
	  } else {
	    document.addEventListener('DOMContentLoaded', fn);
	  }
	}

	function getRandomInt(min, max) {
  		return Math.floor(Math.random() * (max - min + 1) + min);
		}	
</script>
<script src="debounce.js"></script>
<script src="tooltip.js"></script>
<script src="showDiffDetails.js"></script>
XJAVASCRIPTX
<script src="reportActivity.js"></script>
<script>
window.addEventListener("load", reportActivity);
</script>
XCHANGEDARRAYX
</body></html>
FINIS

	return ($theBody);
}

sub TitleDisplay {
	my ($filePath, $fileName) = @_;
	$filePath =~ s!\\!/!g;
	my $currentPath = Win32::GetLongPathName($filePath);
	if (!defined($currentPath) || $currentPath eq '')
		{
		$currentPath = $filePath;
		}

	$filePath = $currentPath;
	$filePath    =~ s!/!\\!g;
	$currentPath =~ s!\\!/!g;
	$currentPath =~ s!//!/!g;
	my $directoryAnchorList = "";

	my $lastSlashPos = rindex($currentPath, '/');
	while ($lastSlashPos > 0)
		{
		$currentPath = substr($currentPath, 0, $lastSlashPos);
		my $directoryAnchor =
"<a href='' onclick='openDirectory(&quot;$currentPath&quot;); return false;'>$currentPath</a><br>";
		$directoryAnchorList .= $directoryAnchor;
		$lastSlashPos = rindex($currentPath, '/');
		}

	my $result =
"<span id=\"viewEditTitle\" class=\"slightShadow\" onmouseover=\"showhint(`$directoryAnchorList`, this, event, '600px', false);\" >$filePath</span>";

	return ($result);
}

# Fill in contents, meta line, and css file names based on extension at end of $filepath.
# Categories:
# 1. not text: PDF, docx, html (for viewing purposes), images.
# 2. pure custom with Table Of Contents (TOC): pl, pm, pod, txt, log, bat, cgi, y.
# 2.1 custom, no TOC: md (Markdown).
# 3.1 CodeMirror (CM) with TOC, no ctag support: go.
# 3.2 CM with TOC, ctag support: cpp, js, etc.
# 4. CM, no TOC: textile, out, other uncommon formats not supported by ctags.
# Note HTML is done above (Category 1.1).
sub GetContentBasedOnExtension {
	my (
		$formH,             $peeraddress,    $filePath,         $clientIsRemote,
		$allowEditing,      $fileContents_R, $usingCM_R,        $meta_R,
		$textTableCSS_R,    $customCSS_R,    $textHolderName_R, $theme,
		$shouldUseMathJaxR, $includeMermaidR
	) = @_;

	# CSS varies: CodeMirror, Markdown, (other) non-CodeMirror.
	# CodeMirror CSS:
	my $cssForCM =
		  '<link rel="stylesheet" type="text/css" href="lib/codemirror.css" />' . "\n"
		. '<link rel="stylesheet" type="text/css" href="addon/dialog/dialog.css" />' . "\n"
		. '<link rel="stylesheet" type="text/css" href="addon/search/matchesonscrollbar.css" />'
		. "\n"
		. '<link rel="stylesheet" type="text/css" media="screen" href="addon/search/cm_small_tip.css" />'
		. "\n"
		. '<link rel="stylesheet" type="text/css" href="cm_viewer.css" />' . "\n"
		. '<link rel="stylesheet" type="text/css" href="addon/scroll/simplescrollbars.css" />'
		. "\n";
	$cssForCM .= CodeMirrorThemeCSS();

	# Determine non-CM CSS theme file. Add it in for non-CodeMirror displays.
	my $nonCmThemeCssFile = NonCodeMirrorThemeCSS($theme, $filePath);

	# For some displays eg txt, @@@ signals a section break "flourish" image.
	# Set it here for all, just in case it's needed.
	SetFlourishLinkBasedOnTheme($theme);

	# Markdown CSS:
	my $cssForMD = '<link rel="stylesheet" type="text/css" href="cm_md.css" />';
	#$cssForMD .= $nonCmThemeCssFile;
	# Non CodeMirror CSS:
	my $cssForNonCm = '<link rel="stylesheet" type="text/css" href="non_cm_text.css" />' . "\n"
		. '<link rel="stylesheet" type="text/css" href="blockquotes.css" />';
	#$cssForNonCm .= $nonCmThemeCssFile;
	# For $textTableCSS variations, some table formatting.
	my $cssForNonCmTables = '<link rel="stylesheet" type="text/css" href="non_cm_tables.css" />';
	#$cssForNonCmTables .= $nonCmThemeCssFile;
	my $cssForPod = '<link rel="stylesheet" type="text/css" href="pod.css" />';
	#$cssForPod .= $nonCmThemeCssFile;


	# 1.2 Images: entire "contents" of the page is just an img link.
	if ($filePath =~ m!\.(png|gif|jpe?g|ico|webp)$!i)
		{
		# Temp, using $port_listen instead of $server_port to open images.
		# I'm working on it. Actually, no, I'm just leaving it.
		GetImageLink($formH, $peeraddress, $port_listen, $fileContents_R);
		$$usingCM_R = 'false';
		# $metaR is not needed.
		}
	# 1.3 PDF
	elsif ($filePath =~ m!\.pdf$!i)
		{
		GetPDF($formH, $peeraddress, $fileContents_R);
		$$usingCM_R = 'false';
		$$meta_R    = '<meta http-equiv="content-type" content="text/html; charset=utf-8">';
		}
	elsif ($filePath =~ m!\.docx$!i)    # old ".doc" is not supported
		{
		GetWordAsText($formH, $peeraddress, $fileContents_R);
		$$usingCM_R = 'false';
		$$meta_R    = '<meta http-equiv="content-type" content="text/html; charset=windows-1252">';
		$$textTableCSS_R = $cssForNonCmTables . $nonCmThemeCssFile;
		$$customCSS_R    = $cssForNonCm;
		}
	# 2. pure custom with TOC: pod, txt, log, bat, cgi, t.
	elsif ($filePath =~ m!\.pod$!i)
		{
		GetPrettyPod($formH, $peeraddress, $clientIsRemote, $allowEditing, 0, $fileContents_R);
		$$usingCM_R        = 'false';
		$$textHolderName_R = 'scrollTextRightOfContents';
		$$meta_R           = '<meta http-equiv="content-type" content="text/html; charset=utf-8">';
		$$customCSS_R      = $cssForNonCm . "\n" . $cssForPod;
		$$textTableCSS_R   = $cssForNonCmTables . $nonCmThemeCssFile;
		}
	elsif ($filePath =~ m!\.(txt|log|bat)$!i)
		{
		# By default this runs the text through a Gloss processor.
		# So all your .txt files are belong to Gloss.
		my $loadFromEditor = 0;
		($$shouldUseMathJaxR, $$includeMermaidR) =
			GetPrettyTextContents($formH, $peeraddress, $clientIsRemote, $allowEditing,
			$fileContents_R, $loadFromEditor, undef);

		$$usingCM_R        = 'false';
		$$textHolderName_R = 'scrollTextRightOfContents';
		$$meta_R           = '<meta http-equiv="content-type" content="text/html; charset=utf-8">';
		# Code block syntax highlighting with lolight,
		# and optional custom CSS, only for .txt files:
		if ($filePath =~ m!\.txt|$!)
			{
			$cssForNonCm .= "\n" . '<link rel="stylesheet" href="lolight_custom.css" />';
			$cssForNonCm .= OptionalCustomCSSforGloss();
			}
		$$customCSS_R    = $cssForNonCm;
		$$textTableCSS_R = $cssForNonCmTables . $nonCmThemeCssFile;
		}
	# 2.1 custom, no TOC: md (Markdown)
	elsif ($filePath =~ m!\.(md|mkd|markdown)$!i)
		{
		my $loadFromEditor = 0;
		GetPrettyMD($formH, $peeraddress, $loadFromEditor, $fileContents_R);
		$$usingCM_R = 'false';
		# IAdd a TOC
		$$textHolderName_R = 'scrollTextRightOfContents';
		$$meta_R           = '<meta http-equiv="content-type" content="text/html; charset=utf-8">';
		$cssForNonCm .= OptionalCustomCSSforMarkdown();
		$$customCSS_R    = $cssForMD . "\n" . $cssForNonCm;
		$$textTableCSS_R = $cssForNonCmTables . $nonCmThemeCssFile;
		}
	else    # CodeMirror is used for display of everything else if possible.
		{
		my $toc = '';
		GetCMToc($filePath, \$toc);
		if ($toc ne '')
			{
			# OUT
			#$toc               = decode_utf8($toc);
			$$textHolderName_R = 'scrollTextRightOfContents';
			$$meta_R      = '<meta http-equiv="content-type" content="text/html; charset=utf-8">';
			$$customCSS_R = $cssForCM . $nonCmThemeCssFile;
			$$fileContents_R = "<div id='scrollContentsList'>$toc</div>"
				. "<div id='scrollTextRightOfContents'></div>";
			}
		else
			{
			$$meta_R      = '<meta http-equiv="content-type" content="text/html; charset=utf-8">';
			$$customCSS_R = $cssForCM . $nonCmThemeCssFile;
			$$fileContents_R = "<div id='scrollText'></div>";
			}
		}
}

# In response to a reload request for non-CM displays, return TOC and text contents.
# Similar to GetContentBasedOnExtension just above.
sub ReloadTocAndContentsNonCM {
	my ($obj, $formH, $peeraddress) = @_;
	my $result = " ";
	if (!defined($formH->{'FULLPATH'}))
		{
		return ($result);
		}
	my $filePath = $formH->{'FULLPATH'};

	my $serverAddr = ServerAddress();

	my $clientIsRemote = 0;
	# If client is on the server then peeraddress can be either 127.0.0.1 or $serverAddr:
	# if client is NOT on the server then peeraddress is not 127.0.0.1 and differs from $serverAddr.
	if (   $peeraddress ne '127.0.0.1'
		&& $peeraddress ne $serverAddr)    #if ($peeraddress ne $serverAddr)
										   #if ($peeraddress ne '127.0.0.1')
		{
		$clientIsRemote = 1;
		}

	my $allowEditing =
		(($clientIsRemote && $AllowRemoteEditing) || (!$clientIsRemote && $AllowLocalEditing));

	my $changeNoticeWasFromEditor = defined($formH->{'useEditor'}) ? $formH->{'useEditor'} : 0;
	$changeNoticeWasFromEditor = ($changeNoticeWasFromEditor eq 'true') ? 1 : 0;
	my $loadFromEditor = $changeNoticeWasFromEditor;

	if ($filePath =~ m!\.(txt|log|bat)$!i)
		{
		# We need to set some values in %LinkerArguments. Needed when setting FLASH links
		# for footnotes during file load for txt files.
		my $useAppForEditing = 0;
		if ($allowEditing)
			{
			$useAppForEditing = (($clientIsRemote && $UseAppForRemoteEditing)
					|| (!$clientIsRemote && $UseAppForLocalEditing));
			}
		my $tfAllowEditing = ($allowEditing) ? 'true' : 'false';

		$LinkerArguments{'REMOTE_VALUE'}     = $clientIsRemote;
		$LinkerArguments{'ALLOW_EDIT_VALUE'} = $tfAllowEditing;
		$LinkerArguments{'USE_APP_VALUE'}    = $useAppForEditing;
		$LinkerArguments{'PEER_ADDRESS'}     = $peeraddress;
		$LinkerArguments{'THE_PATH'}         = uri_escape_utf8($filePath);


		# TEST ONLY
		#print("\$changeNoticeWasFromEditor: |$changeNoticeWasFromEditor|\n");

		GetPrettyTextContents($formH, $peeraddress, $clientIsRemote, $allowEditing, \$result,
			$loadFromEditor, undef);
		}
	elsif ($filePath =~ m!\.(md|mkd|markdown)$!i)
		{
		GetPrettyMD($formH, $peeraddress, $loadFromEditor, \$result);
		}
	elsif ($filePath =~ m!\.pod$!i)
		{
		GetPrettyPod($formH, $peeraddress, $clientIsRemote, $allowEditing, $loadFromEditor,
			\$result);
		}
	# else unsupported file extension

	return ($result);
}

# Return Table of Contents for CodeMirror display.
sub ReloadCMTOC {
	my ($obj, $formH, $peeraddress) = @_;
	my $result = " ";
	if (!defined($formH->{'FULLPATH'}))
		{
		return ($result);
		}
	my $filePath = $formH->{'FULLPATH'};


	my $toc = '';
	GetCMToc($filePath, \$toc);
	if ($toc ne '')
		{
		return ($toc);
		}
	else
		{
		return ('NONE');
		}
}

sub OptionalCustomCSSforGloss {
	my $result         = '';
	my $customFilePath = $CSS_DIR . 'im_gloss.css';
	if (FileOrDirExistsWide($customFilePath))
		{
		$result = "\n" . '<link rel="stylesheet" type="text/css" href="im_gloss.css" />' . "\n";
		}

	return ($result);
}

sub OptionalCustomJSforGloss {
	my $result         = '';
	my $customFilePath = $JS_DIR . 'im_gloss.js';
	if (FileOrDirExistsWide($customFilePath))
		{
		$result = "\n" . '<script src="im_gloss.js"></script>' . "\n";
		}

	return ($result);
}

sub OptionalCustomCSSforMarkdown {
	my $result         = '';
	my $customFilePath = $CSS_DIR . 'im_markdown.css';
	if (FileOrDirExistsWide($customFilePath))
		{
		$result = "\n" . '<link rel="stylesheet" type="text/css" href="im_markdown.css" />' . "\n";
		}

	return ($result);
}

sub OptionalCustomJSforMarkdown {
	my $result         = '';
	my $customFilePath = $JS_DIR . 'im_markdown.js';
	if (FileOrDirExistsWide($customFilePath))
		{
		$result = "\n" . '<script src="im_markdown.js"></script>' . "\n";
		}

	return ($result);
}

# Content for Edit button at top of View. Images don't have an Edit button.
# Word and pdf have an Edit button only if client is on the IntraMine server (!$clientIsRemote).
sub EditButton {
	my ($host, $filePath, $clientIsRemote, $allowEditing) = @_;
	my $result = '';

	# No Edit button if it's an image.
	my $canEdit = ($filePath !~ m!\.(png|gif|jpe?g|ico|webp)$!i);
	if (!$allowEditing)
		{
		$canEdit = 0;
		}
	# No remote Edit for docx|pdf
	if ($canEdit)
		{
		if ($clientIsRemote && $filePath =~ m!\.(docx|pdf)$!i)
			{
			$canEdit = 0;
			}
		}

	# Edit button, text files will open with IntraMine's Editor or your preferred app,
	# the final decision being made in viewerlinks.js#editOpen().
	if (!$canEdit)
		{
		;    # leave action empty
		}
	else
		{
		$result = <<'FINIS';
<a href='' onclick='editOpen("XFILEPATHX"); return false;'><input class="submit-button" type="submit" value="Edit" /></a>
FINIS

		my $encFilePath = $filePath;

		# Leave out my $encFilePath = encode_utf8($filePath);
		$encFilePath =~ s!\\!/!g;
		$encFilePath =~ s!^file\:///!!;
		# Leave out prob not needed $encFilePath = &HTML::Entities::encode($encFilePath);
		$result =~ s!XFILEPATHX!$encFilePath!;
		}

	return ($result);
}

sub ShowHideDiffsButton {
	my $result = <<'FINIS';
<a href='' onclick='toggleDiffs(); return false;'><input id="togglediffs" class="submit-button" type="submit" value="Hide diffs" title="Show/hide git diffs, current saved vs last commit" /></a>
FINIS

	return ($result);
}

# If we arrived at this View from Search results, get highlight information for inserting
# into the returned page: see XHIGHLIGHTITEMSX in FullFileTemplate().
# For non-CodeMirror files, just poke the individual search words into an array.
# For CodeMirror, build a list of all the hits in the text of the file,
# array of "[line, charStart, charEnd]". Only the first 50 hits are done for CodeMirror.
# For non-CodeMirror files, the price of marking all occurrences is we must avoid
# marking one or two-letter words, otherwise things stall out in large files.
sub InitialHighlightItems {
	my ($formH, $usingCM, $searchItems) = @_;
	my $highlightItems = '';

	# Fix quotes.
	$searchItems =~ s!%22!"!g;
	# And spaces
	$searchItems =~ s!%20! !g;
	# And apostrophes.
	$searchItems =~ s!XXXAPOSSXXX!'!g;    # See elasticsearcher.pm#FormatHitResults()

	if ($searchItems ne '')
		{
		my $forExactPhrase = ($searchItems =~ m!^\"!);
		# Fix up special characters such as ' X_DX '.
		DecodeSpecialNonWordCharacters(\$searchItems);
		$searchItems = lc($searchItems);
		$searchItems =~ s!\"!!g;
		my @items = split(/ +/, $searchItems);

		for (my $i = 0 ; $i < @items ; ++$i)
			{
			$items[$i] = encode_utf8($items[$i]);
			$items[$i] =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/eg;
			}

		if ($usingCM eq 'true')
			{
			if ($forExactPhrase)
				{
				@items = ();
				push @items, $searchItems;
				}
			GetCodeMirrorSearchHitPositions($formH, \@items, \$highlightItems);
			}
		else
			{
			if ($forExactPhrase)
				{
				if (length($searchItems) > 3)    # was 2
					{
					$highlightItems = "\"$searchItems\"";
					}
				}
			else
				{
				my $numItems = @items;
				my $numSoFar = 0;
				for (my $i = 0 ; $i < $numItems ; ++$i)
					{
					if (length($items[$i]) > 3)    # was 2
						{
						if ($numSoFar == 0)
							{
							$highlightItems = "\"$items[$i]\"";
							}
						else
							{
							$highlightItems .= ",\"$items[$i]\"";
							}
						++$numSoFar;
						}
					}
				}
			}
		}

	my $toggleHitsButton = '';
	if ($highlightItems ne '')
		{
		$toggleHitsButton =
'<input onclick="toggleInitialSearchHits();" id="sihits" class="submit-button" type="submit" value="Hide Initial Hits" />';
		}

	return ($highlightItems, $toggleHitsButton);
}

sub DecodeSpecialNonWordCharacters {
	my ($txtR) = @_;

	$$txtR =~ s! *X_DX *!\.!g;
	$$txtR =~ s!X_DSX([A-Za-z])!\$$1!g;
	$$txtR =~ s!X_LX([A-Za-z])!\~$1!g;
	$$txtR =~ s!X_PCX([A-Za-z])!\%$1!g;
	$$txtR =~ s!X_ATX([A-Za-z])!\@$1!g;
}

sub PositionToggle {
	my $result =
'<input onclick="toggle();" onmouseover="showToggleHint(this, event);" id="togglehits" class="submit-button" type="submit" value="Toggle" />';
	return ($result);
}

sub InlineHoverButton {
	my ($filePath) = @_;
	my $result = '';
	if ($filePath !~ m!\.txt$!i)
		{
		return ($result);
		}
	$result =
'<input onclick="toggleImagesButton();" id="inlineImages" class="submit-button" type="submit" value="Inline Images" />';

	return ($result);
}

sub NonCodeMirrorThemeCSS {
	my ($themeName, $filePath) = @_;
	# If css file doesn't exist, return '';
	# Location is .../IntraMine/css_for_web_server/viewer_themes/$themeName.css
	my $cssPath = BaseDirectory() . 'css_for_web_server/viewer_themes/' . $themeName . '_IM.css';
	if (FileOrDirExistsWide($cssPath) != 1)
		{
		# TEST ONLY
		#print("ERROR could not find |$cssPath|\n");
		return ('');
		}

	my $imCssResult = "\n"
		. '<link rel="stylesheet" type="text/css"  href="/viewer_themes/'
		. $themeName
		. '_IM.css">' . "\n";

	# Perl left in here, but not used - CodeMirror is being used instead.
	my $perlCssResult = '';
	if ($filePath =~ m!\.(p[lm]|cgi|t)$!i)
		{
		my $perlCssPath =
			BaseDirectory() . 'css_for_web_server/viewer_themes/' . $themeName . '_Pl.css';
		if (FileOrDirExistsWide($perlCssPath) == 1)
			{
			$perlCssResult = "\n"
				. '<link rel="stylesheet" type="text/css"  href="/viewer_themes/'
				. $themeName
				. '_Pl.css">' . "\n";
			}
		}

	return ($imCssResult . $perlCssResult);
}

sub CodeMirrorThemeCSS {
	my $cssFiles = <<'FINIS';
<link rel="stylesheet" type="text/css"  href="/theme/3024-day.css">
<link rel="stylesheet" type="text/css"  href="/theme/3024-night.css">
<link rel="stylesheet" type="text/css"  href="/theme/abbott.css">
<link rel="stylesheet" type="text/css"  href="/theme/abcdef.css">
<link rel="stylesheet" type="text/css"  href="/theme/ambiance.css">
<link rel="stylesheet" type="text/css"  href="/theme/ayu-dark.css">
<link rel="stylesheet" type="text/css"  href="/theme/ayu-mirage.css">
<link rel="stylesheet" type="text/css"  href="/theme/base16-dark.css">
<link rel="stylesheet" type="text/css"  href="/theme/bespin.css">
<link rel="stylesheet" type="text/css"  href="/theme/base16-light.css">
<link rel="stylesheet" type="text/css"  href="/theme/blackboard.css">
<link rel="stylesheet" type="text/css"  href="/theme/cobalt.css">
<link rel="stylesheet" type="text/css"  href="/theme/colorforth.css">
<link rel="stylesheet" type="text/css"  href="/theme/dracula.css">
<link rel="stylesheet" type="text/css"  href="/theme/duotone-dark.css">
<link rel="stylesheet" type="text/css"  href="/theme/duotone-light.css">
<link rel="stylesheet" type="text/css"  href="/theme/eclipse.css">
<link rel="stylesheet" type="text/css"  href="/theme/elegant.css">
<link rel="stylesheet" type="text/css"  href="/theme/erlang-dark.css">
<link rel="stylesheet" type="text/css"  href="/theme/gruvbox-dark.css">
<link rel="stylesheet" type="text/css"  href="/theme/hopscotch.css">
<link rel="stylesheet" type="text/css"  href="/theme/icecoder.css">
<link rel="stylesheet" type="text/css"  href="/theme/isotope.css">
<link rel="stylesheet" type="text/css"  href="/theme/juejin.css">
<link rel="stylesheet" type="text/css"  href="/theme/lesser-dark.css">
<link rel="stylesheet" type="text/css"  href="/theme/liquibyte.css">
<link rel="stylesheet" type="text/css"  href="/theme/lucario.css">
<link rel="stylesheet" type="text/css"  href="/theme/material.css">
<link rel="stylesheet" type="text/css"  href="/theme/material-darker.css">
<link rel="stylesheet" type="text/css"  href="/theme/material-palenight.css">
<link rel="stylesheet" type="text/css"  href="/theme/material-ocean.css">
<link rel="stylesheet" type="text/css"  href="/theme/mbo.css">
<link rel="stylesheet" type="text/css"  href="/theme/mdn-like.css">
<link rel="stylesheet" type="text/css"  href="/theme/midnight.css">
<link rel="stylesheet" type="text/css"  href="/theme/monokai.css">
<link rel="stylesheet" type="text/css"  href="/theme/moxer.css">
<link rel="stylesheet" type="text/css"  href="/theme/neat.css">
<link rel="stylesheet" type="text/css"  href="/theme/neo.css">
<link rel="stylesheet" type="text/css"  href="/theme/night.css">
<link rel="stylesheet" type="text/css"  href="/theme/nord.css">
<link rel="stylesheet" type="text/css"  href="/theme/oceanic-next.css">
<link rel="stylesheet" type="text/css"  href="/theme/panda-syntax.css">
<link rel="stylesheet" type="text/css"  href="/theme/paraiso-dark.css">
<link rel="stylesheet" type="text/css"  href="/theme/paraiso-light.css">
<link rel="stylesheet" type="text/css"  href="/theme/pastel-on-dark.css">
<link rel="stylesheet" type="text/css"  href="/theme/railscasts.css">
<link rel="stylesheet" type="text/css"  href="/theme/rubyblue.css">
<link rel="stylesheet" type="text/css"  href="/theme/seti.css">
<link rel="stylesheet" type="text/css"  href="/theme/shadowfox.css">
<link rel="stylesheet" type="text/css"  href="/theme/solarized.css">
<link rel="stylesheet" type="text/css"  href="/theme/the-matrix.css">
<link rel="stylesheet" type="text/css"  href="/theme/tomorrow-night-bright.css">
<link rel="stylesheet" type="text/css"  href="/theme/tomorrow-night-eighties.css">
<link rel="stylesheet" type="text/css"  href="/theme/ttcn.css">
<link rel="stylesheet" type="text/css"  href="/theme/twilight.css">
<link rel="stylesheet" type="text/css"  href="/theme/vibrant-ink.css">
<link rel="stylesheet" type="text/css"  href="/theme/xq-dark.css">
<link rel="stylesheet" type="text/css"  href="/theme/xq-light.css">
<link rel="stylesheet" type="text/css"  href="/theme/yeti.css">
<link rel="stylesheet" type="text/css"  href="/theme/idea.css">
<link rel="stylesheet" type="text/css"  href="/theme/darcula.css">
<link rel="stylesheet" type="text/css"  href="/theme/yonce.css">
<link rel="stylesheet" type="text/css"  href="/theme/zenburn.css">
FINIS

	return ($cssFiles);
}

# CodeMirror JavaScript and non-CodeMirror JS are rather different, especially in the way that
# such things as links and highlights are handled. For non-CodeMirror, links and highlights
# are put right in the HTML, whereas CodeMirror links and highlights are handled with
# overlay markers (for an overview of that, see https://codemirror.net/doc/manual.html#markText).
sub CodeMirrorJS {
	my $jsFiles = <<'FINIS';
<script src="lib/codemirror.js" ></script>
<script src="addon/mode/loadmode.js"></script>
<script src="mode/meta.js"></script>
<script src="addon/dialog/dialog.js"></script>
<script src="addon/search/search.js"></script>
<script src="addon/scroll/simplescrollbars.js"></script>
<script src="addon/scroll/annotatescrollbar.js"></script>
<script src="addon/search/matchesonscrollbar.js"></script>
<script src="addon/search/searchcursor.js"></script>
<script src="addon/search/match-highlighter.js"></script>
<script src="addon/search/jump-to-line.js"></script>
<script src="addon/edit/matchbrackets.js"></script>

<script src="intramine_config.js"></script>
<script src="spinner.js"></script>
<script src="websockets.js"></script>
<script src="restart_editor_viewer.js"></script>
<script src="topnav.js"></script>
<script src="todoFlash.js"></script>
<script src="chatFlash.js"></script>
<script src="isW.js" ></script>
<script src="horrible.js" ></script>
<script src="cmViewerStart.js" ></script>
<script src="viewerLinks.js" ></script>
<script src="cmAutoLinks.js" ></script>
<script src="cmTocAnchors.js" ></script>
<script src="cmViewerMobile.js" ></script>
<script src="showHideTOC.js" ></script>
<script src="cmShowSearchItems.js" ></script>
<script src="indicator.js" ></script>
<script src="cmToggle.js" ></script>
<script src="cmScrollTOC.js" ></script>
<script src="dragTOC.js" ></script>
<script src="go2def.js" ></script>
<!-- <script src="viewer_auto_refresh.js" ></script> -->
<script src="reload.js" ></script>
<script src="cmHandlers.js" ></script>
<script src="showHideDiffs.js" ></script>
FINIS

	return ($jsFiles);
}

# JavaScript for non-CodeMirror "custom" views (text, Markdown, and a few others).
sub NonCodeMirrorJS {
	my $jsFiles = <<'FINIS';
<script src="intramine_config.js"></script>
<script src="spinner.js"></script>
<script src="websockets.js"></script>
<script src="restart_editor_viewer.js"></script>
<script src="topnav.js"></script>
<script src="todoFlash.js"></script>
<script src="chatFlash.js"></script>
<script src="isW.js" ></script>
<script src="mark.min.js" ></script>
<script src="wordAtInsertionPt.js" ></script>
<script src="LightRange.min.js" ></script>
<script src="commonEnglishWords.js" ></script>
<script src="horrible.js" ></script>
<script src="viewerStart.js" ></script>
<script src="autoLinks.js" ></script>
<script src="showHideTOC.js" ></script>
<script src="viewerLinks.js" ></script>
<script src="indicator.js" ></script>
<script src="toggle.js" ></script>
<script src="scrollTOC.js" ></script>
<!-- <script src="viewer_auto_refresh.js" ></script> -->
<script src="reload.js" ></script>
<script src="dragTOC.js" ></script>
<script src="go2def.js" ></script>
<script src="viewer_hover_inline_images.js" ></script>
<script src="showHideDiffs.js" ></script>
<script>
hideSpinner();
</script>
FINIS

	return ($jsFiles);
}

# "req=loadfile" handling. For CodeMirror views, the text is loaded by JavaScript after the
# page starts up, see cmViewerStart.js#loadFileIntoCodeMirror().
sub LoadTheFile {
	my ($obj, $formH, $peeraddress) = @_;
	my $result = '';

	my $filepath = defined($formH->{'file'}) ? $formH->{'file'} : '';
	if ($filepath eq '')
		{
		return ('XXXTHIS_IS_ACTUALLY_AN_EMPTY_FILEXXX');
		}
	$filepath = &HTML::Entities::decode($filepath);

	my $changeNoticeWasFromEditor = defined($formH->{'useEditor'}) ? $formH->{'useEditor'} : 0;
	$changeNoticeWasFromEditor = ($changeNoticeWasFromEditor eq 'true') ? 1 : 0;
	my $loadFromEditor = $changeNoticeWasFromEditor;

	if ($loadFromEditor)
		{
		my $dummy = '';
		if (!LoadFromEditor($filepath, \$dummy, \$result))
			{
			$result = uri_escape_utf8(ReadTextFileDecodedWide($filepath));
			if ($result eq '' && FileOrDirExistsWide($filepath) == 1)
				{
				$result = 'XXXTHIS_IS_ACTUALLY_AN_EMPTY_FILEXXX';
				}
			}
		else
			{
			# TEST ONLY
			#print("Loaded from Editor\n");

			$result = uri_escape_utf8($result);
			}
		}
	else
		{
		$result = uri_escape_utf8(ReadTextFileDecodedWide($filepath));
		if ($result eq '' && FileOrDirExistsWide($filepath) == 1)
			{
			$result = 'XXXTHIS_IS_ACTUALLY_AN_EMPTY_FILEXXX';
			}
		}

	return ($result);
}

# Open a directory link using Windows File Explorer.
sub OpenDirectory {
	my ($obj, $formH, $peeraddress) = @_;
	my $result  = 'OK';
	my $dirPath = defined($formH->{'dir'}) ? $formH->{'dir'} : '';
	if ($dirPath eq '')
		{
		$result = 'ERROR, no directory supplied!';
		}
	else
		{
		$dirPath =~ s!^file\:///!!g;

		# DAAAMM this is ugly.
		# https://www.perlmonks.org/?node_id=1162804
		$dirPath = Encode::encode("CP1252", $dirPath);

		system('start', '', $dirPath);
		}

	return ($result);
}

# Straight HTML. Note resulting page has no TopNav.
sub GetHTML {
	my ($formH, $peeraddress, $contentsR) = @_;
	my $filePath = $formH->{'FULLPATH'};

	$$contentsR = "";
	my $sourceFileH = GetExistingReadFileHandleWide($filePath);

	if (!defined($sourceFileH))
		{
		my $exists = FileOrDirExistsWide($filePath);
		if ($exists == 1)
			#if (-f $filePath)
			{
			$$contentsR .= "Error, could not open $filePath.";
			}
		else
			{
			$$contentsR .= "Error, $filePath does not exist.";
			}
		return;
		}

	my $inStr = '';
	my $line  = '';
	my @lines;
	while ($line = <$sourceFileH>)
		{
		chomp $line;
		push @lines, $line;
		}
	close $sourceFileH;

	$$contentsR .= join("\n", @lines);
}

sub GetImageLink {
	my ($formH, $peeraddress, $port, $contentsR) = @_;
	my $fileLocation = $formH->{'FULLPATH'};
	my $serverAddr   = ServerAddress();

	$fileLocation =~ s!%!%25!g;
	$fileLocation = &HTML::Entities::encode($fileLocation);

	my $imagePath = "http://$serverAddr:$port/$fileLocation";
	$$contentsR = "<img src='$imagePath'>";
}

# PDF: requires having swarmserver.pm#Respond() add a couple of headers to response.
sub GetPDF {
	my ($formH, $peeraddress, $contentsR) = @_;
	my $fileLocation = $formH->{'FULLPATH'};
	$$contentsR = GetBinFile($fileLocation);

	# Add two extra headers to force PDF to open in browser.
	# Microsoft Edge is fine, tho it doesn't show <title>. Chrome just plain won't do it directly,
	# probably another "you don't have a clue what you're doing, let us protect you" issue.
	# Chrome works if install "PDF Viewer" extension (no need to disable Chrome's builtin PDF plugin
	# at chrome://plugins).
	my $extraHeadersA = $formH->{'EXTRAHEADERSA'};
	push @$extraHeadersA, "Content-Type: application/pdf";
	my $fileName = FileNameFromPath($fileLocation);
	push @$extraHeadersA, "Content-Disposition: inline; filename=\"$fileName\"";
}

# Pull plain text with almost no formatting out of a Word docx file.
sub GetWordAsText {
	my ($formH, $peeraddress, $contentsR) = @_;
	my $fileLocation = $formH->{'FULLPATH'};

	my $docxReader = docx2txt->new();
	$docxReader->ShowHyperlinks();
	$docxReader->ShowListNumbering();

	my $contents = $docxReader->Contents($fileLocation);

	$$contentsR = "";
	$$contentsR .= "<div id='scrollText'><table><tbody>" . $contents . '</tbody></table></div>';
}

# Markdown.
sub GetPrettyMD {
	my ($formH, $peeraddress, $loadFromEditor, $contentsR) = @_;
	my $filePath   = $formH->{'FULLPATH'};
	my $dir        = lc(DirectoryFromPathTS($filePath));
	my $serverAddr = ServerAddress();
	$$contentsR = "";    #"<hr />";

	# TEST ONLY
	#my $t1 = time;

	my $octets;
	if ($loadFromEditor)
		{
		if (!LoadFromEditor($filePath, $contentsR, \$octets))
			{
			if (!LoadTextFileContents($filePath, $contentsR, \$octets))
				{
				return;
				}
			}
		}
	elsif (!LoadTextFileContents($filePath, $contentsR, \$octets))
		{
		return;
		}

	# Turn GitHub-sourced images of the form
	# ![..](...)
	# into
	# ![..](...?raw=true).
	my @lines = split(/\n/, $octets);
	for (my $i = 0 ; $i < @lines ; ++$i)
		{
		if ($lines[$i] =~ m!\!\[[^\]]+]\([^)]+\)!)
			{
			$lines[$i] =~ s!(\!\[[^\]]+]\([^)]+)\)!$1\?raw\=true\)!;
			}
		}
	$octets = join("\n", @lines);

	# Using hoedown.pm now, it's slightly better at handling Github-Flavored Markdown.
	my $html = markdown($octets,
		extensions => HOEDOWN_EXT_TABLES | HOEDOWN_EXT_FENCED_CODE | HOEDOWN_EXT_FOOTNOTES |
			HOEDOWN_EXT_AUTOLINK | HOEDOWN_EXT_STRIKETHROUGH | HOEDOWN_EXT_MATH |
			HOEDOWN_EXT_SPACE_HEADERS);
	# Older approach.
	# my $m = Text::MultiMarkdown->new(
	# 	empty_element_suffix => '>',
	# 	tab_width            => 4,
	# 	use_wikilinks        => 0,
	# );
	# my $html = $m->markdown($octets);

	my $toc = '';
	GetTOCFromMarkdownHTML(\$html, \$toc);

	$$contentsR .= "<div id='scrollContentsList'>" . $toc . "</div>";

	my $bottomShim = "<p id='bottomShim'></p>";
	$$contentsR .= "<div id='scrollTextRightOfContents'>" . $html . "$bottomShim</div>";

	$$contentsR = encode_utf8($$contentsR);

	# TEST ONLY
	# my $elapsed = time - $t1;
	# my $ruffElapsed = substr($elapsed, 0, 6);
	# Monitor("Load time for $filePath: $ruffElapsed seconds");
	# Result: worst case 0.6 seconds per 1,000 lines, acceptable.
	# Call it 2,000 lines per second.
}

# An experiment, abandoned.
sub xMakeCmarksForFile {
	my ($filePath, $dir) = @_;
	my $cmark_dir    = FullDirectoryPath('CMARK_DIR');
	my $cmarkEXE     = $cmark_dir . 'cmark.exe';
	my $tempFilePath = '';
	my $tempDir      = '';
	#my $proc;
	my $outputFileBase = $LogDir . 'temp/cmark';
	my $randomInteger  = random_int_between(1001, 60000);
	my $outputFilePath = $outputFileBase . $port_listen . time . $randomInteger . '.html';
	my $file           = "output.txt";
	my $didit;

	# Run a .bat filel to call Pandoc.
	$didit = RunPandocViaBat($filePath, $outputFilePath);

	# Run a .bat file to call cmark. OUT, doesn't do tables or headers
	### $didit = RunCmarkViaBat($filePath, $outputFilePath);

	if (!$didit)
		{
		my $status = Win32::FormatMessage(Win32::GetLastError());
		Monitor("MakeCtagsForFile Error |$status|, could not run $cmarkEXE!");
		return ('');
		}

	return ($outputFilePath);

	# Can't get STDIN redirected, giving up on this approach.
	# {
	# open my $oldin, '<&', \*STDIN or (return(ErrorOnRedirect('OLDIN', $filePath, $1)));
	# open my $oldout, '>&', \*STDOUT or (return(ErrorOnRedirect('OLDOUT', $filePath, $1)));
	# close STDIN;
	# open(STDIN, '<', '$filePath') or (return(ErrorOnRedirect('IN', $filePath, $1)));
	# close STDOUT;
	# open(STDOUT, '>', '$outputFilePath') or (return(ErrorOnRedirect('OUT', $filePath, $1)));

	# $didit =  Win32::Process::Create($proc, $cmarkEXE, " -t html", 0, 0, $dir);

	# # Is '&' right? Try leaving out: no difference.
	# close STDIN;
	# open STDIN, '<&', $oldin or (return(ErrorOnRedirect('RESTOREIN', $filePath, $1)));
	# close $oldin;
	# close STDOUT;
	# open STDOUT, '<&', $oldout or (return(ErrorOnRedirect('RESTOREOUT', $filePath, $1)));
	# close $oldout;
	# }

	# if (!$didit)
	# 	{
	# 	my $status = Win32::FormatMessage( Win32::GetLastError() );
	# 	Monitor("MakeCtagsForFile Error |$status|, could not run $cmarkEXE!");
	# 	return('');
	# 	}

	# while (defined($proc))
	# 	{
	# 	usleep(100000); # 0.1 seconds
	# 	}

	# return($outputFilePath);
}

sub ErrorOnRedirect {
	my ($action, $path, $err) = @_;
	Monitor("Error $action $path: |$err|");
	return ('');
}

# Not used.
sub RunPandocViaBat {
	my ($filePath, $outputFilePath) = @_;
	my $outputFileBase = $LogDir . 'temp/cmark';
	my $randomInteger  = random_int_between(1001, 60000);
	my $batPath = $outputFileBase . 'tempbat' . $port_listen . '_' . time . $randomInteger . '.bat';
	my $cmark_dir = FullDirectoryPath('CMARK_DIR');
	my $pandocEXE = "P:/temp/pandoc-3.7.0.1-windows-x86_64/pandoc-3.7.0.1/pandoc.exe";

	MakeDirectoriesForFile($batPath);

	my $outFileH = FileHandle->new("> $batPath")
		or return (BatError("FILE ERROR could not make |$batPath|!"));
	### TEMP PUT binmode($outFileH, ":utf8");
	### TEMP OUT print $outFileH "chcp 65001\n";
	print $outFileH '@echo off' . "\n";
	print $outFileH "\"$pandocEXE\" -f markdown_mmd -t html5 <\"$filePath\" >\"$outputFilePath\"\n";
	print $outFileH 'exit /b' . "\n";

	# Self-destruct.
	# TEMP OUT print $outFileH "del \"%~f0\"\n";
	close($outFileH);

	# Run the bat.
	my $proc;
	my $status = 'OK';

	Win32::Process::Create($proc, $ENV{COMSPEC}, "/c $batPath", 0, 0, ".")
		|| ($status = 'bad');
	if ($status ne 'OK')
		{
		return (0);
		}

	# TEST ONLY
	print("Create status OK.\n");

	my $breaker = 0;
	while (defined($proc) && ++$breaker <= 50)
		{
		usleep(100000);    # 0.1 seconds
						   # TEST ONLY
		Monitor("breaker $breaker");
		}

	### TEMP OUT unlink($batPath); DO NOT CALL if there's a del above

	return (1);
}

sub RunCmarkViaBat {
	my ($filePath, $outputFilePath) = @_;
	my $outputFileBase = $LogDir . 'temp/cmark';
	my $randomInteger  = random_int_between(1001, 60000);
	my $batPath = $outputFileBase . 'tempbat' . $port_listen . '_' . time . $randomInteger . '.bat';
	my $cmark_dir = FullDirectoryPath('CMARK_DIR');
	my $cmarkEXE  = $cmark_dir . 'cmark.exe';

	MakeDirectoriesForFile($batPath);

	my $outFileH = FileHandle->new("> $batPath")
		or return (BatError("FILE ERROR could not make |$batPath|!"));
	### TEMP OUT binmode($outFileH, ":utf8");
	### TEMP OUT print $outFileH "chcp 65001\n";
	print $outFileH '@echo off' . "\n";
	print $outFileH "\"$cmarkEXE\" <\"$filePath\" >\"$outputFilePath\"\n";
	print $outFileH 'exit /b' . "\n";

	# Self-destruct.
	# TEMP OUT print $outFileH "del \"%~f0\"\n";
	close($outFileH);

	# Run the bat.
	my $proc;
	my $status = 'OK';

	Win32::Process::Create($proc, $ENV{COMSPEC}, "/c $batPath", 0, 0, ".")
		|| ($status = 'bad');
	if ($status ne 'OK')
		{
		return (0);
		}

	# TEST ONLY
	print("Create status OK.\n");

	my $breaker = 0;
	while (defined($proc) && ++$breaker <= 10)
		{
		usleep(100000);    # 0.1 seconds
		}

	### TEMP OUT unlink($batPath); DO NOT CALL if there's a del above

	return (1);
}

sub BatError {
	my ($msg) = @_;
	Monitor($msg);
	return (0);
}

sub GetTOCFromMarkdownHTML {
	my ($htmlR, $tocR) = @_;
	$$tocR = "<ul>\n";
	my $text     = $$htmlR;
	my @lines    = split(/\n/, $text);
	my $numLines = @lines;
	my @tocEntries;

	# Looking for lines like
	# <h2 id="intraminesservices">IntraMine's services</h2>
	my $lineNum = 1;
	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		if ($lines[$i] =~ m!^<h(\d)\s+id="([^"]+)">([^<]+)<!)
			{
			my $headerLevel   = $1;
			my $id            = $2;
			my $headerText    = $3;
			my $contentsClass = 'h' . $headerLevel;
			my $jumper =
"<li class='$contentsClass'><a onclick=\"mdJump('$id', '$lineNum');\">$headerText</a></li>";
			push @tocEntries, $jumper;
			}
		++$lineNum;
		}

	$$tocR .= join("\n", @tocEntries);
	$$tocR .= "</ul>\n";
}

# NOT FINISHED, doesn't handle lists (among other things probably).
sub AddLineNumbersToMarkdown {
	my ($htmlR) = @_;
	my $text = $$htmlR;

	# Split into lines.
	my @lines = split(/\n/, $text);
	# Add table rows, except within an existing table.
	my $lineNum     = 1;
	my $numLines    = @lines;
	my $inATable    = 0;        # Avoid putting tables in tables.
	my $inMainTable = 0;
	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		if (index($lines[$i], '<table>') == 0)
			{
			$inATable = 1;
			if ($inMainTable)
				{
				$lines[$i] = '</table>' . $lines[$i];
				$inMainTable = 0;
				}
			}
		elsif (index($lines[$i], '</table>') == 0)
			{
			$lines[$i]   = $lines[$i] . '<table>';
			$inATable    = 0;
			$inMainTable = 1;
			}
		elsif ($inATable)
			{
			;    # Experiment, try doing nothing
			}
		else
			{
			if (!$inMainTable)
				{
				$lines[$i] = '<table>' . $lines[$i];
				$inMainTable = 1;
				}
			my $rowID = 'R' . $lineNum;
			$lines[$i] = "<tr id='$rowID'><td n='$lineNum'></td><td>" . $lines[$i] . '</td></tr>';
			}

		++$lineNum;
		}

	$$htmlR = join("\n", @lines);
}

# Call LoadPodFileContents() to get an HTML version using Pod::Simple::HTML,
# then use html2gloss.pm to convert that to Gloss.
# Finally, pass that through GetPrettyTextFileContents() to convert the
# Gloss text to HTML for display. Whew.
sub GetPrettyPod {
	my ($formH, $peeraddress, $clientIsRemote, $allowEditing, $loadFromEditor, $contentsR) = @_;
	my $filePath   = $formH->{'FULLPATH'};
	my $dir        = lc(DirectoryFromPathTS($filePath));
	my $serverAddr = ServerAddress();
	$$contentsR = "";

	my $octets;
	if (!LoadPodFileContents($filePath, $loadFromEditor, \$octets))
		{
		return;
		}

	# Convert HTML tags and text to Gloss equivalents. See html2gloss.pm
	my $p = html2gloss->new();
	my $contentsInrawGloss;
	$p->htmlToGloss(\$octets, \$contentsInrawGloss);


	# TEST ONLY
	# Dump what we have so far.
	#WriteTextFileWide("C:/perlprogs/IntraMine/test/test_pod_4_gloss.txt", $contentsInrawGloss);


	# Convert to Gloss HTML display with GetPrettyTextContents().
	$loadFromEditor = 0;
	GetPrettyTextContents($formH, $peeraddress, $clientIsRemote, $allowEditing, $contentsR,
		$loadFromEditor, \$contentsInrawGloss);
}

# An attempt at a pleasing and useful view of text files.
# This is the main implementation of Gloss, IntraMine's markdown variant
# optimized for intranet use.
# All text (.txt) files are run through Gloss processing, see Gloss.txt for details. There are
# FLASH links and hover images and headings and tables and lists and Go2 and all that.
# A Table of Contents down the left side lists headings.
# Alas, handling POD files introduces a light fog of special cases.
sub GetPrettyTextContents {
	my ($formH, $peeraddress, $clientIsRemote, $allowEditing, $contentsR, $loadFromEditor, $sourceR)
		= @_;
	# Return value, whether to include MathJax JavaScript.
	my $includeMathJax = 0;
	my $serverAddr     = ServerAddress();

	my $filePath = $formH->{'FULLPATH'};
	my $dir      = lc(DirectoryFromPathTS($filePath));
	$$contentsR = "";    # "<hr />";

	# glossary files get a table of contents listing glossary terms,
	# in alphabetical order.
	my $isGlossaryFile = 0;
	if ($filePath =~ m![\\/]$GLOSSARYFILENAME$!i || $filePath =~ m![\\/]glossary.txt$!i)
		{
		$isGlossaryFile = 1;
		}

	my $doingPOD = 0;
	my $inPre    = 0;    # POD only, are we in a <pre> element?
	my $octets;
	my $loadedFromEditor = 0;

	# GetPrettyPod calls this sub with loaded source.
	# Pod sends a lot of placeholders such as XAX, XPOLBX, XALBX etc
	# that are removed or replaced below if $doingPOD is set
	# - see html2gloss.pm for details on why they are needed.
	if (defined($sourceR))
		{
		$doingPOD = 1;

		$octets = $$sourceR;
		}
	else
		{
		if ($loadFromEditor)
			{
			if (!LoadFromEditor($filePath, $contentsR, \$octets))
				{
				if (!LoadTextFileContents($filePath, $contentsR, \$octets))
					{
					return (0);
					}
				}
			else
				{
				$octets .= "\n\n";    # This helps with a footnote at the very bottom.
				$loadedFromEditor = 1;
				}
			}
		elsif (!LoadTextFileContents($filePath, $contentsR, \$octets))
			{
			return (0);
			}
		}

	# Pull raw (inline) HTML and footnotes.
	$octets = ReplaceHTMLAndFootnoteswithKeys($octets);

	# Preserve consecutive blank lines at bottom.
	$octets .= "\nx";
	my @lines = split(/\n/, $octets);
	pop @lines;
	if ($loadedFromEditor)
		{
		pop @lines;
		pop @lines;
		}

	my $numLines = @lines;

	# If we are using MathJax, each math line needs to start and
	# end with a delimiter, so we force that here.
	# Well, delimiting each math line didn't work. The alternative, below,
	# is to gather all consecutive math lines into a single table cell.
	# if ($UseMathJaxInTxt)
	# 	{
	# 	DelimitMathJaxLines(\@lines, $numLines);
	# 	}

	InitSectionLinksSeen();

	my @jumpList;
	my $lineNum            = 1;
	my $orderedListNum     = 0;
	my $secondOrderListNum = 0;
	my $unorderedListDepth = 0;    # 0 1 2 for no list, top level, second level.
	my $justDidHeadingOrHr = 0;
	# Rev May 14 2021, track whether within TABLE, and skip lists, hr, and heading if so.
	# We are in a table from a line that starts with TABLE|[_ \t:.-]? until a line with no tabs.
	# Or a "toothpick" table, with '|' in a header row and a delimiter row with at least one '|'.
	my $inATable            = 0;
	my $haveGlossTables     = 0;
	my $haveToothpickTables = 0;
	my $inACodeBlock        = 0;    # Set if see CODE on a line by itself,
									# continue until ENDCODE on a line by itself.

	# Well I've put myself in a pickle by supporting ^#+ to signal headings.
	# IntraMine's own intramine_config.txt starts lines with # to indicate comments.
	# There is no great fix for that. But we check the first 20 lines here, and
	# if enough start with # then turn off octothorpe headings. Also turn off if
	# we same the same number of hashes on two consecutive lines. Later, we require
	# a blank line before a heading and a space between '#' and the heading text.
	my $allowOctothorpeHeadings = 1;    # Whether to do ## Markdown headings
	my $numOctos                = 0;    # Too many means probably not headings
	my $lineIsBlank             = 1;
	my $lineBeforeIsBlank       = 1;    # Initally there is no line before, so it's kinda blank:)
	my $linesToCheck            = 20;
	my $hasSameHashesInARow     = 0;    # Consecutive # or ## etc means not headings
	my $previousHashesCount     = 0;
	if ($linesToCheck > $numLines)
		{
		$linesToCheck = $numLines;
		}
	if ($linesToCheck)
		{
		for (my $i = 0 ; $i < $linesToCheck ; ++$i)
			{
			if (index($lines[$i], '#') == 0)
				{
				++$numOctos;
				$lines[$i] =~ m!^(#+)!;
				my $startHashes        = $1;
				my $currentHashesCount = length($startHashes);
				if ($currentHashesCount == $previousHashesCount)
					{
					$hasSameHashesInARow = 1;
					}
				$previousHashesCount = $currentHashesCount;
				}
			else
				{
				$previousHashesCount = 0;
				}
			}
		my $headingRatio = $numOctos / ($linesToCheck + 0.0);
		# .25 is admittedly somewhat arbitrary and untested.
		if ($headingRatio > .25 || $hasSameHashesInARow)
			{
			$allowOctothorpeHeadings = 0;
			}
		}

	# Gloss, aka minimal Markdown.
	my $inlineIndex = 1;    # Key numbers start at 1.

	# GFM-style link and image tracking.
	InitMarkdownReferences();

	# Block quote tracking.
	my @bqLineNumber;
	my @bqLevelClass;       # bq, bq1, bq2...
	my $bqBaseClass = 'bq';
	# Block quote tracking, just for equations.
	# Strictly speaking a hash isn't needed, but there won't be many entries.
	my %equationBqLevelForI;    # $equationBqLevelForI{$i} = 0..max indent level

	InitLineNumberCorrections();

	# For git diff markers in the left gutter.
	my $haveChangedLines = GetChangedLinesArray($filePath);

	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		# Remember GFM-style link and img reference definitions, and
		# note lines with potential references.
		if (index($lines[$i], "[") >= 0 || index($lines[$i], "![") >= 0)
			{
			NoteMarkdownRef($lines[$i], $i);
			}

		# Pick up on block quote lines, starting with '>'. Remove the
		# block quote marker(s), remember nesting level for down below at the end.
		if (index($lines[$i], ">") >= 0 && $i > 1 && $lines[$i] =~ m!^\s*>!)
			{
			# First dump any opening whitespace, it's not used.
			$lines[$i] =~ s!^\s+!!;
			# Remove the '>'(s) and any following spaces or tabs.
			# Revision, do not remove trailing whitespace. It's wanted in
			# CODE blocks as the initial code indent.
			my $count = 0;
			while (index($lines[$i], '>') == 0)
				{
				++$count;
				$lines[$i] =~ s!^>!!;
				if ($lines[$i] =~ m!^\s+>!)
					{
					$lines[$i] =~ s!^\s+!!;
					}
				}

			my $bqNestNumber = $count - 1;
			my $bqClass      = $bqBaseClass;
			if ($bqNestNumber > 0)    # Nested block quotes, class bq1, bq2...
				{
				if ($bqNestNumber > $MaxBlockQuoteNumber)
					{
					$bqNestNumber = $MaxBlockQuoteNumber;
					}
				$bqClass .= $bqNestNumber;
				}

			# Are we at the start of an equation?
			# Note below around #2400 if we hit an equation start we skip $i ahead
			# to the end of the equation, so only the start will be seen here.
			if (   (index($lines[$i], '$$') == 0 && $lines[$i] !~ m!^\$\$\w!)
				|| index($lines[$i], '\[') == 0
				|| index($lines[$i], '\begin') == 0)
				{
				$equationBqLevelForI{$i} = $bqNestNumber;
				}
			else    # just a regular blockquote, not for an equation
				{
				push @bqLineNumber, $i;
				push @bqLevelClass, $bqClass;
				}
			}

		# Turn GitHub-sourced images of the form
		# ![..](...)
		# into
		# ![..](...?raw=true). They don't display,
		# but at least the link works.
		if ($lines[$i] =~ m!\!\[[^\]]+]\([^)]+\)!)
			{
			$lines[$i] =~ s!(\!\[[^\]]+]\([^)]+)\)!$1\?raw\=true\)!;
			}

		# Skip raw HTML markers, adjust line count.
		# XXHHXX . $index . 'XLX' . $lineCount
		if (index($lines[$i], 'XXHHXX') == 0)
			{
			my $lpos = -1;
			if (($lpos = index($lines[$i], 'XLX')) > 0)
				{
				# Require $index to be in strict sequence. This
				# reduces errors caused by user entering a line
				# that mimics an XXHHXX line used for inline HTML
				# removal and subsequent replacement.
				# REMOVED, $index can be out of sequence due to
				# mermaid diagrams.
				my $fullKey = substr($lines[$i], 0, $lpos);
				my $index   = substr($fullKey,   6);    # 6 == length('XXHHXX')
				if (
					$index =~ m!^\d+$!
					#&& $index == $inlineIndex
					&& InlineHTMLKeyIsDefined($fullKey)
					)
					{
					++$inlineIndex;
					my $lineCount = substr($lines[$i], $lpos + 3);
					RememberLineNumberCorrecton($i, $lineNum, $lineCount);
					my $firstLine = $lineNum;
					my $lastLine  = $lineNum + $lineCount - 1;
					$lines[$i] .= " data-first-line='$firstLine' data-last-line='$lastLine'";
					$lineNum += $lineCount;
					next;
					}
				}
			}

		# Blank out footnote markers and adjust line count
		if (index($lines[$i], 'XXFNXX') == 0)
			{
			my $lpos = -1;
			my $rpos = -1;
			if (   ($lpos = index($lines[$i], 'XLX')) > 0
				&& ($rpos = index($lines[$i], 'XINDX')) > $lpos
				&& FootNoteIsDefined($lines[$i]))
				{
				$lpos += 3;
				my $lineCount = substr($lines[$i], $lpos, $rpos - $lpos);
				RememberLineNumberCorrecton($i, $lineNum, $lineCount);
				my $firstLine = $lineNum;
				my $lastLine  = $lineNum + $lineCount - 1;
				my $key       = $lines[$i];
				RememberFootnoteLines($key, $firstLine, $lastLine);
				$lineNum += $lineCount;
				$lines[$i] = '';
				next;
				}
			}

		$lineBeforeIsBlank = $lineIsBlank;
		if ($lines[$i] eq '')
			{
			$lineIsBlank = 1;
			}
		else
			{
			$lineIsBlank = 0;
			}

		# A fairly early check to see if we're in a TABLE.
		# Some things just below depend on it.
		if (!$inATable || $inATable == 1)
			{
			if ($lines[$i] =~ m!^TABLE($|[_ \t:.-])!)
				{
				$inATable = 1;
				++$haveGlossTables;
				}
			elsif ($inATable && $lines[$i] !~ m!\t!)
				{
				$inATable = 0;
				}
			}
		# Check for toothpick tables too.
		if (!$inATable || $inATable == 2)
			{
			if (   $i < $numLines - 1
				&& $lines[$i + 1] =~ m!^[+= |:\-]+$!
				&& index($lines[$i + 1], '|') >= 0
				&& index($lines[$i],     '|') >= 0)
				{
				$inATable = 2;
				++$haveToothpickTables;
				}
			elsif ($inATable && index($lines[$i], '|') < 0)
				{
				$inATable = 0;
				}
			}

		# See if we're entering or leaving a code block.
		# A code block starts with 'CODE' on a line by itself,
		# and ends with 'ENDCODE' on a line by itself.
		# CODE/ENDCODE is replaced by 'XSTARTCB_FLX',
		# and intervening lines have 'XSTARTCBX' added
		# at the beginning. Later, viewerStart.js#finishStartup()
		# will delete the markers and wrap lines in <pre> elements,
		# and lolight will style them when the page is ready.
		if (!$doingPOD && !$inATable)
			{
			if (
				   $lines[$i] eq 'CODE'
				|| (!$inACodeBlock && $lines[$i] =~ m!^ {0,3}````*\s*[^`]*$!)
				|| (!$inACodeBlock && $lines[$i] =~ m!^ {0,3}~~~~?\s*[^~]*$!)
				|| (  !$inACodeBlock
					&& $lines[$i] =~ m!^ {0,3}~~~~~~*\s*[^~]*$!
					&& $lines[$i - 1] =~ m!^<tr.+><td.+><td></td></tr>!)
				)
				{
				$inACodeBlock = 1;
				$lines[$i] = 'XSTARTCB_FLX';
				}
			elsif ($lines[$i] eq 'ENDCODE'
				|| ($inACodeBlock == 1 && $lines[$i] =~ m!^ {0,3}````*\s*$!)
				|| ($inACodeBlock == 1 && $lines[$i] =~ m!^ {0,3}~~~~*\s*$!))
				{
				$lines[$i] = 'XSTARTCB_FLX';
				$inACodeBlock = 0;
				}
			}

		# Highlight code blocks. Actual highlighting is done by
		# viewerStart.js#finishStartup().
		if ($inACodeBlock == 1)
			{
			if ($lines[$i] ne 'XSTARTCB_FLX')
				{
				if ($lines[$i] eq '')
					{
					$lines[$i] = 'XSTARTCBX ' . $lines[$i] . 'XENDCBX';
					}
				else
					{
					$lines[$i] = 'XSTARTCBX' . $lines[$i] . 'XENDCBX';
					}
				}
			}

		# Code blocks, done with at least four leading spaces or a tab: do line by line
		# trimming four spaces or the tab.
		if ($inACodeBlock != 1)
			{
			if (index($lines[$i], '    ') == 0)
				{
				$lines[$i]    = substr($lines[$i], 4);
				$lines[$i]    = 'XSTARTCBX ' . $lines[$i] . 'XENDCBX';
				$inACodeBlock = 2;
				}
			elsif (index($lines[$i], "\t") == 0 && !$inATable)
				{
				$lines[$i]    = substr($lines[$i], 1);
				$lines[$i]    = 'XSTARTCBX ' . $lines[$i] . 'XENDCBX';
				$inACodeBlock = 2;
				}
			else
				{
				$inACodeBlock = 0;
				}
			}

		# Rmove XINDTX for all lines, and count how many. These only come from .pod files.
		my $indentClass = '';
		if ($doingPOD && (my $indentPos = index($lines[$i], 'XINDTX')) >= 0)
			{
			my $indentLevel = 0;
			while ($indentPos >= 0)
				{
				++$indentLevel;
				$lines[$i] = substr($lines[$i], 0, $indentPos) . substr($lines[$i], $indentPos + 6);
				$indentPos = index($lines[$i], 'XINDTX');
				}
			if ($indentLevel == 1)
				{
				$indentClass = 'onePodIndent';
				}
			elsif ($indentLevel == 2)
				{
				$indentClass = 'twoPodIndents';
				}
			elsif ($indentLevel == 3)
				{
				$indentClass = 'threePodIndents';
				}
			elsif ($indentLevel >= 4)
				{
				$indentClass = 'fourPodIndents';
				}
			}

		AddEmphasis(\$lines[$i], $doingPOD);

		# After fooling AddEmphasis() with a one or more of XNBSX placeholder in place of
		# any trailing space, we can put the space back. Pod only.
		if ($doingPOD)
			{
			$lines[$i] =~ s!XNBSX! !g;
			}

		if (!$inATable)
			{
			# Special <pre> starts and ends XSPREX XEPREX from html2gloss.pm for POD files.
			# These are just horizontal rules, marking the start and end of <pre> sections.
			my $didPodPreRule = 0;
			if ($doingPOD && $lines[$i] =~ m!^\s*(X[SE]PRX)\s*$!)
				{
				my $preSignal = $1;
				if (index($preSignal, 'S') > 0)
					{
					$inPre = 1;
					}
				else
					{
					$inPre = 0;
					}
				PreRule(\$lines[$i], $lineNum, $indentClass);
				$didPodPreRule = 1;
				}
			else
				{
				# Convert unordered (bullet) and numbered lists to final form.
				# Skip if a heading underline follows.
				if (   $i == $numLines - 1
					|| $lines[$i + 1] !~ m!^ {0,3}[_\*=~-][_\*=~-][_\*=~-][_\*=~-][_\*=~-]+$!)
					{
					UnorderedList(\$lines[$i], \$unorderedListDepth, $indentClass, $doingPOD);
					OrderedList(\$lines[$i], \$orderedListNum, \$secondOrderListNum, $indentClass);
					}
				}

			if ($doingPOD)
				{
				# Translate XXAXX (an asterisk standin from POD) to *. We've waited until
				# here because '*' is important in AddEmphasis() and UnorderedList().
				$lines[$i] =~ s!XXAXX!\*!g;

				# And remove XPOLBX (Pod Ordered List Blocker), that was blocking the interpretation
				# of a line starting with a number as being a Gloss ordered list item.
				$lines[$i] =~ s!XPOLBX!!g;
				}

			if (!$didPodPreRule)
				{
				# Hashed heading eg ## Heading. Require blank line before # heading
				# (or first line).
				if (   $allowOctothorpeHeadings
					&& $lines[$i] =~ m!^ {0,3}#+\s+!
					&& ($lineBeforeIsBlank || !$HashHeadingRequireBlankBefore))
					{
					Heading(\$lines[$i], undef, undef, \@jumpList, $i);
					$justDidHeadingOrHr = 1;
					}
				# Underlines -> hr or heading. Heading requires altering line before underline.
				elsif ($i > 0 && $lines[$i] =~ m!^ {0,3}[_\*=~-][_\*=~-]([_\*=~-]+)$!)
					{
					my $underline = $1;
					if (length($underline) <= 2)    # ie three or four total
						{
						HorizontalRule(\$lines[$i], $lineNum, $indentClass);
						}
					elsif ($justDidHeadingOrHr ==
						0)    # a heading - put in anchor and add to jump list too
						{
						Heading(\$lines[$i], \$lines[$i - 1], $underline, \@jumpList, $i);
						}
					else      # treat like any ordinary line
						{
						my $rowID = 'R' . $lineNum;
						$lines[$i] =
							  "<tr id='$rowID'><td n='$lineNum'></td><td>"
							. $lines[$i]
							. '</td></tr>';
						}
					$justDidHeadingOrHr = 1;
					}
				# Anchors, gotta put them in all the way down so links to them work.
				elsif (index($lines[$i], 'XALBX') >= 0)
					{
					Anchor(\$lines[$i]);
					my $rowID     = 'R' . $lineNum;
					my $classAttr = ClassAttribute('', $indentClass);
					$lines[$i] =
						  "<tr id='$rowID'><td n='$lineNum'></td><td$classAttr>"
						. $lines[$i]
						. '</td></tr>';
					$justDidHeadingOrHr = 0;
					}
				else    # Pick up MathJax  and glossary TOC entries, or treat like any ordinary line
					{
					# Detect equations. Math block start delimiter must be flush left
					# (note inline math is not detected separately here).
					# Math block delimiters:
					# $$...$$
					# \[...\]
					# \begin...\end
					my $justDidSomeMathJax = 0;
					if (   (index($lines[$i], '$$') == 0 && $lines[$i] !~ m!^\$\$\w!)
						|| index($lines[$i], '\[') == 0
						|| index($lines[$i], '\begin') == 0)
						{
						if ($UseMathJaxInTxt)
							{
							# Set return value to 1, meaning include JavaScript for MathJax.
							# MathJax uses a lot of memory, so we only include it if math
							# is actually present.
							$includeMathJax     = 1;
							$justDidSomeMathJax = 1;

							# The goal is to collect all consecutive "math" lines
							# in a single cell, wrapped in a separate <table>. That because
							# MathJax has starting XML for each chunk that says "hello I am
							# pretending to be a table row".
							my $endDelimiter = '';
							if (index($lines[$i], '$$') == 0)
								{
								$endDelimiter = '$$';
								}
							elsif (index($lines[$i], '\[') == 0)
								{
								$endDelimiter = '\]';
								}
							elsif (index($lines[$i], '\begin') == 0)
								{
								$endDelimiter = '\end';
								}
							# else maintenance error
							else
								{
								print(
									"MAINTENANCE ERROR at intramine_viewer.pl, unknown delimiter!\n"
								);
								}

							if ($endDelimiter ne '')
								{
								my $rowID = 'R' . $lineNum;
								# Now find the line with the end delimiter.
								if (index($lines[$i], $endDelimiter, 2) > 0)
									{
									MakeMathJaxFirstLine(\$lines[$i], $lineNum, $lineNum);
									}
								else
									{
									# Block quoted with '>'? If so, the first line has been stripped
									# of those, we need to also strip any additional lines
									# while picking up on the end delimiter. Fun.
									my $weAreIndented = defined($equationBqLevelForI{$i}) ? 1 : 0;
									my $indentDivStartWithClass = '';
									my $indentDivEndWithClass   = '';
									if ($weAreIndented)
										{
										my $indentLevel =
											($equationBqLevelForI{$i} > 0)
											? $equationBqLevelForI{$i}
											: '';
										my $eqIndentClassName = $bqBaseClass . '_eq' . $indentLevel;
										$indentDivStartWithClass =
											"<div class='$eqIndentClassName'>";
										$indentDivEndWithClass = "</div>";
										}

									$lines[$i] =
										  "</tbody></table>$indentDivStartWithClass<table><tbody>\n"
										. "<div class='mathJaxWrapper'>"
										. $lines[$i];

									my $iInitial = $i;
									++$i;
									while ($i < $numLines && index($lines[$i], $endDelimiter) < 0)
										{
										# Indented? Strip '>'.
										if ($weAreIndented)
											{
											$lines[$i] =~ s!^\s+!!;
											while (index($lines[$i], '>') == 0)
												{
												$lines[$i] =~ s!^>!!;
												if ($lines[$i] =~ m!^\s+>!)
													{
													$lines[$i] =~ s!^\s+!!;
													}
												}
											}
										$lines[$iInitial] .= "\n" . $lines[$i];
										# Don't forget to empty out the original line. I mention
										# this because I did.
										$lines[$i] = '';
										++$i;    # NOTE we are skipping along to the next line.
										}
									# Do the last line and finish the table row.
									# Strip any leading '>' too.
									if ($i < $numLines)
										{
										if ($weAreIndented)
											{
											$lines[$i] =~ s!^\s+!!;
											while (index($lines[$i], '>') == 0)
												{
												$lines[$i] =~ s!^>!!;
												if ($lines[$i] =~ m!^\s+>!)
													{
													$lines[$i] =~ s!^\s+!!;
													}
												}
											}

										$lines[$iInitial] .= "\n"
											. $lines[$i]
											. "</div>" . "\n"
											. "</tbody></table>$indentDivEndWithClass<table class='imt'><tbody>";
										$lines[$i] = '';
										}
									else
										{
										if ($weAreIndented)
											{
											$lines[$i - 1] =~ s!^\s+!!;
											while (index($lines[$i - 1], '>') == 0)
												{
												$lines[$i - 1] =~ s!^>!!;
												if ($lines[$i - 1] =~ m!^\s+>!)
													{
													$lines[$i - 1] =~ s!^\s+!!;
													}
												}
											}

										$lines[$iInitial] .= "\n"
											. $lines[$i - 1]
											. "</div>" . "\n"
											. "</tbody></table>$indentDivEndWithClass<table class='imt'><tbody>";
										$lines[$i - 1] = '';
										}

									RememberLineNumberCorrecton($i, $lineNum, $i - $iInitial);
									my $firstLine = $lineNum;
									my $lastLine  = $lineNum + $i - $iInitial;
									MakeMathJaxFirstLine(\$lines[$iInitial], $firstLine, $lastLine);
									$lineNum += $i - $iInitial;
									}
								}
							}
						}

					if ($isGlossaryFile)
						{
						if ($lines[$i] =~ m!^\s*(.+?[^\\]):!)
							#if ($lines[$i] =~ m!^([^:]+)\:!)
							{
							my $term          = $1;
							my $anchorText    = lc(AnchorForGlossaryTerm($term));
							my $contentsClass = 'h2';
							my $jlStart =
"<li class='$contentsClass' im-text-ln='$lineNum'><a href='#$anchorText'>";
							my $jlEnd = "</a></li>";
							push @jumpList, $jlStart . $term . $jlEnd;
							}
						# For display, remove '\' from '\:'.
						# ARG too soon! See AddGlossaryAnchor().
						#$lines[$i] =~ s!\\:!:!g;
						}

					if (!$justDidSomeMathJax)
						{
						my $rowID     = 'R' . $lineNum;
						my $classAttr = ClassAttribute('', $indentClass);
						$lines[$i] =
							  "<tr id='$rowID'><td n='$lineNum'></td><td$classAttr>"
							. $lines[$i]
							. '</td></tr>';
						}
					$justDidHeadingOrHr = 0;
					}
				}
			}
		else    # In a table, nothing special done yet - see just below, PutTablesInText().
			{
			# Put contents in table, separate cells for line number and line proper
			my $rowID = 'R' . $lineNum;
			$lines[$i] = "<tr id='$rowID'><td n='$lineNum'></td><td>" . $lines[$i] . '</td></tr>';
			$justDidHeadingOrHr = 0;
			}

		# Add background color to <pre> lines.
		if ($inPre && $inPre++ > 1)
			{
			$lines[$i] =~ s!^<tr !<tr class='pre_line' !;
			}

		MarkBodyGitDiff(\$lines[$i], $lineNum);
		++$lineNum;
		}

	# Tables.
	if ($haveGlossTables)
		{
		PutTablesInText(\@lines);
		}

	if ($haveToothpickTables)
		{
		PutToothpickTablesInText(\@lines);
		}

	# Gutter diff marks,
	#my $numLines         = @lines;
	# 	my @changedLines     = (0) x ($numLines + 1);
	# 	my @lineTypes        = (0) x ($numLines + 1);
	# 	my $haveChangedLines = GetChangedLinesArray($filePath, \@changedLines, \@lineTypes);
	# 	my $diffMouseHandlersShrunkRow =
	# "onclick='diffMarkerClickedShrunkRow(event)' onmouseover='overDiffMarker(event)' onmouseout='outOfDiffMarker(event)'";
	# 	my $diffMouseHandlers =
	# "onclick='diffMarkerClicked(event)' onmouseover='overDiffMarker(event)' onmouseout='outOfDiffMarker(event)'";

	if (!$isGlossaryFile)
		{
		# Put in internal links that reference headers within the current document.
		for (my $i = 0 ; $i < @lines ; ++$i)
			{
			AddInternalLinksToLine(\${lines [$i]});
			}
		}
	else    # a glossary file, add anchors (well id's actually).
		{
		for (my $i = 0 ; $i < @lines ; ++$i)
			{
			AddGlossaryAnchor(\${lines [$i]});
			}
		}

	# Git Diff markers. Revision, this is TOO LATE.
	#DoGitDiffsForTextView(\@lines, $filePath);

	# Put in GFM-style reference links and images.
	my $numPotentialReferenceLines = NumRefLines();
	for (my $k = 0 ; $k < $numPotentialReferenceLines ; ++$k)
		{
		my $lineI = LineIndex($k);
		PutInReferences(\${lines [$lineI]});
		}

	my $includeMermaid = 0;

	# Assemble the table of contents and text.
	# Special treatment (optional) for an contents.txt file with "contents" as the first line;
	# Style it up somewhat to more resemble a proper (old-fashioned) Table Of Contents.
	if (IsSpecialIndexFile($filePath, \@lines))
		{
		MakeSpecialIndexFileLookSpecial(\@lines);
		my $specialImageBackgroundImage = CVal('SPECIAL_INDEX_BACKGROUND');
		$$contentsR .=
"<div id='specialScrollTextRightOfContents' style='background-image: url(\"$specialImageBackgroundImage\");'><div id='special-index-wrapper'><table><tbody>"
			. join("\n", @lines)
			. '</tbody></table></div></div>';
		}
	else
		{
		# Block quotes: add class reflecting block quote level.
		# TABLE rows can have more than two cells, either td or th.
		my $numBlockQuoteLines = @bqLineNumber;
		my $inATable           = 0;
		for (my $i = 0 ; $i < $numBlockQuoteLines ; ++$i)
			{
			my $lineI   = $bqLineNumber[$i];
			my $bqClass = $bqLevelClass[$i];
			BlockQuote(\${lines [$lineI]}, $bqClass, \$inATable);
			}

		# As a special exception, glossary TOC entries are sorted alphabetically
		# rather than in order of occurrence.
		if ($isGlossaryFile)
			{
			@jumpList = sort TocSort @jumpList;
			}

		unshift @jumpList, "<li class='h2' im-text-ln='1'><a href='#top-of-document'>TOP</a></li>";
		unshift @jumpList, "<ul>";
		$$contentsR .= "<div id='scrollContentsList'>" . join("\n", @jumpList) . '</ul></div>';
		my $bottomShim = "<p id='bottomShim'></p>";

		# Replace raw HTML placeholders with original HTML. Add footnotes.
		$includeMermaid = ReplaceKeysWithHTMLAndFootnotes(\@lines, $numLines, $filePath);

		my $topSpan = '';
		if (defined($lines[0]))
			{
			$topSpan = "<span id='top-of-document'></span>";
			}

		$$contentsR .=
			  "<div id='scrollTextRightOfContents'>$topSpan<table class='imt'><tbody>"
			. join("\n", @lines)
			. "</tbody></table>$bottomShim</div>";
		}

	if (!defined($sourceR))
		{
		$$contentsR = encode_utf8($$contentsR);
		}

	#DumpCorrections();

	return ($includeMathJax, $includeMermaid);
}

{ ##### Markdown references, link and image.
my %ReplacementForReference;
my %ReplacementForimageReference;
my @LineIndexForPotentialReference;

sub InitMarkdownReferences {
	%ReplacementForReference        = ();
	@LineIndexForPotentialReference = ();
}

sub NumRefLines {
	my $numLines = @LineIndexForPotentialReference;
	return ($numLines);
}

sub LineIndex {
	my ($i) = @_;
	my $lineIdx = $LineIndexForPotentialReference[$i];
	return ($lineIdx);
}

sub NoteMarkdownRef {
	my ($line, $i) = @_;
	if (index($line, ']') > 0)
		{
		# Is it a definition or a reference?
		if ($line =~ m!^ {0,3}\[.+?]:!)
			{
			# Definition, cook up HTML version and remember it.
			MakeAndRememberRefDef($line);
			}
		else
			{
			push @LineIndexForPotentialReference, $i;
			}
		}
}

# Link:
# ^[key phrase]: URL or <URL> optional spaces and "title" or 'title' or (title)
# Image:
# ^![... then same as link
# Put HTML entry in $ReplacementForReference{'key phrase'}.
sub MakeAndRememberRefDef {
	my ($line) = @_;
	if ($line =~ m!^[ ]{0,3}\[([^\]]+)\]:\s*<?([^\s>]+)>?(?:\s+["'(]([^"')]*)["')])?\s*$!)
		{
		my $label    = $1;
		my $url      = $2;
		my $title    = defined($3) ? $3 : '';
		my $titleStr = '';
		if ($title ne '')
			{
			$title =~ s!'!&#39!g;
			$title =~ s!"!&quot;!g;
			$titleStr = " title='$title'";
			}

		my $repString = "<a href='$url' target='_blank'$titleStr>$label</a>";
		$ReplacementForReference{lc($label)} = $repString;

		# For images.
		$label =~ s!'!&#39!g;
		$label =~ s!"!&quot;!g;
		my $altStr = " alt='$label'";
		$repString = "<img src='$url'$titleStr$altStr />";
		$ReplacementForimageReference{lc($label)} = $repString;
		#print("label |$label|, url |$url|, title |$title|\n");
		}
}

sub PutInReferences {
	my ($txtR)  = @_;
	my $line    = $$txtR;
	my $didARef = 0;

	my @repStrR;
	my @repLenR;
	my @repStartPosR;

	my $didSups = PreserveSups(\$line);

	while ($line =~
m!(\[\!\[([^\]]+)\](\[|\()([^(\]]+)(\]|\))\]\[([^\]]+)\])|(\!?\[([^\]]+)\]\[([^\]]+)\])|(\!?\[(.+?)\]\[\])|(\!?\[(.+?)\])!g
		)
		#while ($line =~ m!(\!?\[(.+?)\])!g)
		{
		# Which of the four parts matched?
		# Part 1: (\[\!\[([^\]]+)\](\[|\()([^(\]]+)(\]|\))\]\[([^\]]+)\]) parens 1..6
		# part 2: (\!?\[([^\]]+)\]\[([^\]]+)\]) parens 7 8 9
		# part 3: (\!?\[(.+?)\]\[\]) parens 10 11
		# part 4: (\!?\[(.+?)\]) parens 12 13
		my $goodMatch = 0;
		my $repString = '';
		my $match     = '';
		if (defined($1))
			{
			# [![moon](moon.jpg)][label]
			# [label]: /uri title="title" (optional)
			# <p><a href="/uri" title="title"><img src="moon.jpg" alt="moon" /></a></p>
			# [![anchor text][img label]][link label]
			$match = $1;
			my $anchorText   = $2;
			my $imageLabel   = $4;
			my $lcImageLabel = lc($imageLabel);
			my $linkLabel    = $6;
			my $lcLabel      = lc($linkLabel);
			my $imgString    = '';
			my $linkString   = '';

			if (defined($ReplacementForimageReference{$imageLabel}))
				{
				$imgString = $ReplacementForimageReference{$imageLabel};
				}
			else
				{
				my $imgAlt = $anchorText;
				$imgAlt =~ s!'!&#39!g;
				$imgAlt =~ s!"!&quot;!g;
				$imgString = "<img src='$imageLabel' alt='$imgAlt' />";
				}

			if (defined($ReplacementForReference{$lcLabel}))
				{
				$linkString = $ReplacementForReference{$lcLabel};
				}

			if ($imgString ne '' && $linkString ne '')
				{
				$goodMatch = 1;
				# Put img in anchor
				$repString = $linkString;
				$repString =~ s!>[^<]+<!>$imgString<!;
				}

			#print("Part 1 \$match |$match|\n");
			}
		elsif (defined($7))
			{
			$match = $7;
			my $linkText   = $8;
			my $label      = $9;
			my $lcLabel    = lc($label);
			my $doingImage = 0;

			#print("Part 2 \$match |$match|\n");

			if (index($match, '!') == 0)
				{
				$doingImage = 1;
				if (defined($ReplacementForimageReference{$label}))
					{
					$goodMatch = 1;
					my $newAlt = $linkText;
					$newAlt =~ s!'!&#39!g;
					$newAlt =~ s!"!&quot;!g;
					$repString = $ReplacementForimageReference{$label};
					$repString =~ s!alt='[^']+'!alt='$newAlt'!;
					}
				}
			else
				{
				if (defined($ReplacementForReference{$label}))
					{
					$goodMatch = 1;
					$repString = $ReplacementForReference{$label};
					$repString =~ s!>[^<]+<!>$linkText<!;
					}
				}
			}
		elsif (defined($10))
			{
			$match = $10;
			my $label      = lc($11);
			my $doingImage = 0;

			#print("Part 3 \$match |$match|\n");

			if (index($match, '!') == 0)
				{
				$doingImage = 1;
				if (defined($ReplacementForimageReference{$label}))
					{
					$goodMatch = 1;
					$repString = $ReplacementForimageReference{$label};
					}
				}
			else
				{
				if (defined($ReplacementForReference{$label}))
					{
					$goodMatch = 1;
					$repString = $ReplacementForReference{$label};
					}
				}
			}
		elsif (defined($12))
			{
			$match = $12;
			my $label      = lc($13);
			my $doingImage = 0;

			#print("Part 4 \$label |$label|\n");

			if (index($match, '!') == 0)
				{
				$doingImage = 1;
				if (defined($ReplacementForimageReference{$label}))
					{
					$goodMatch = 1;
					$repString = $ReplacementForimageReference{$label};
					}
				}
			else
				{
				if (defined($ReplacementForReference{$label}))
					{
					$goodMatch = 1;
					$repString = $ReplacementForReference{$label};
					}
				}
			}
		# TEST ONLY
		else
			{
			;    #print("MAINTENANCE ERROR in intramine_viewer.pl#PutInReferences!\n");
			}

		if ($goodMatch)
			{
			#print("Putting match.\n");

			my $startPos  = $-[0];
			my $repLength = length($match);

			push @repStrR,      $repString;
			push @repLenR,      $repLength;
			push @repStartPosR, $startPos;
			$didARef = 1;
			}
		}    # while

	my $numReps = @repStrR;
	for (my $j = $numReps - 1 ; $j >= 0 ; --$j)
		{
		substr($line, $repStartPosR[$j], $repLenR[$j], $repStrR[$j]);
		}

	if ($didARef && $didSups)
		{
		RestoreSups(\$line);
		}

	if ($didARef)
		{
		$$txtR = $line;
		}
}

}    ##### Markdown references



# Block quotes: indent, vertical stripe, a bit of background color.
sub BlockQuote {
	my ($txtR, $bqClass, $inATableR) = @_;
	my $line                 = $$txtR;
	my $doLastQuotedTableRow = 0;
	my $tdPos                = -1;

	# Block quoted tables are "special" (arg).
	if (($tdPos = index($line, "<table")) > 0)
		{
		$$inATableR = ($$inATableR) ? 0 : 1;
		if (!$$inATableR)
			{
			$doLastQuotedTableRow = 1;
			}
		else
			{
			$doLastQuotedTableRow = 0;
			}

		my $bqClassApplied = $bqClass;

		# If we have just entered a "real" table, it needs a class to indicate that
		# the first column should be wider. Classes are non_cm_text.css .bt, bt1 etc.
		if ($$inATableR)
			{
			my $tableClass = substr($bqClass, 0, 1) . 't' . substr($bqClass, 2);
			if (index($line, "<table class=", $tdPos) > 0)
				{
				my $beforeT = substr($line, 0, $tdPos + 14);
				my $afterT  = substr($line, $tdPos + 14);
				$line = $beforeT . "$tableClass " . $afterT;
				}
			else    # no class yet
				{
				my $beforeT = substr($line, 0, $tdPos + 6);
				my $afterT  = substr($line, $tdPos + 6);
				$line = $beforeT . " class='$tableClass'" . $afterT;
				}
			}

		# Do caption.
		my $captionPos = -1;
		if (($captionPos = index($line, "<caption")) > 0)
			{
			# 	# +8 for the length of "<caption".
			my $bqClassApplied = $bqClass . '_as';
			my $beforeCaption  = substr($line, 0, $captionPos + 8);
			my $afterCaption   = substr($line, $captionPos + 8);
			$line = $beforeCaption . " class='$bqClassApplied'" . $afterCaption;
			}


		# Do row if $doLastQuotedTableRow
		if ($doLastQuotedTableRow)
			{
			# Apply background color to the row.
			$tdPos = index($line, "<tr");
			if ($tdPos >= 0)
				{
				my $appliedClass = substr($bqClass, 0, 2);
				$appliedClass .= '_tr';    # Typ bq_tr
				if (index($line, "<tr class=") == $tdPos)
					{
					my $beforeTr = substr($line, 0, $tdPos + 11);
					my $afterTr  = substr($line, $tdPos + 11);
					$line = $beforeTr . "$appliedClass " . $afterTr;
					}
				else
					{
					my $beforeTr = substr($line, 0, $tdPos + 3);
					my $afterTr  = substr($line, $tdPos + 3);
					$line = $beforeTr . " class='$appliedClass'" . $afterTr;
					}
				}

			$line =~ s!</table>!</table></div>!;
			}
		elsif ($$inATableR)
			{
			$line =~ s!<table!<div style='background-color: #F2F8F2; width: 100%'><table!;
			}
		}

	elsif (!$$inATableR)
		{
		# Find first and second td/th on line. We need both. Else look for table.
		my $firstTdPos = index($line, "<td");

		if ($firstTdPos > 0)
			{
			$tdPos = $firstTdPos;
			my $bFClass = $bqClass;
			# bf (blockquote first td/th) class is named same as bq, bq 1 etc
			# except the'q' becomes an 'f'.
			$bFClass = substr($bqClass, 0, 1) . 'f' . substr($bqClass, 2);

			# Put padding on the first td with .bfN
			# and put italics on the second td with bqN.
			# Then wrap the line in a new table.
			# Typical lines incoming:
			# <tr id='R4'><td n='4'></td><td>This is a test.</td></tr>
			# <tr id='R6'><td n='6'></td><td><p class='outdent-unordered'>&nbsp;&bull; first item</p></td></tr>
			if (index($line, "<td class=") > 0)
				{
				# Aso pick up the 11 chars "<td class=['"]]"
				my $beforeTD = substr($line, 0, $firstTdPos + 11);
				my $afterTD  = substr($line, $firstTdPos + 11);
				$line = $beforeTD . "$bFClass " . $afterTD;
				}
			else    # no class on the first td/th
				{
				# Insert " class='bq'"
				my $beforeTD = substr($line, 0, $tdPos + 3);
				my $afterTD  = substr($line, $tdPos + 3);
				$line = $beforeTD . " class='$bFClass'" . $afterTD;
				}

			if ($tdPos >= 0)
				{
				++$tdPos;
				$tdPos = index($line, "<td", $tdPos);
				if ($tdPos > 0)
					{
					if (index($line, "<td class=", $tdPos) >= 0)
						{
						# Aso pick up the 11 chars "<td class=['"]]"
						my $beforeTD = substr($line, 0, $tdPos + 11);
						my $afterTD  = substr($line, $tdPos + 11);
						$line = $beforeTD . "$bqClass " . $afterTD;
						}
					else
						{
						my $beforeTD = substr($line, 0, $tdPos + 3);
						my $afterTD  = substr($line, $tdPos + 3);
						$line = $beforeTD . " class='$bqClass'" . $afterTD;
						}
					}
				}

			# Wrap the line in its own table, with a div to extend background color to the right.
			# Light green, but gray for CODE blocks (at this point signalled by
			# XSTARTCB at the start of actual text).
			my $codeStart = index($line, 'XSTARTCB', $tdPos + 13) - $tdPos - 13;
			if ($codeStart >= 0 && $codeStart <= 5)
				{
				$line =
"</tbody></table><div style='background-color: rgb(243, 243, 243); width: 100%'><table class='imt'><tbody>"
					. $line
					. "</tbody></table></div><table class='imt'><tbody>";
				}
			else
				{
				$line =
"</tbody></table><div style='background-color: #F2F8F2; width: 100%'><table class='imt'><tbody>"
					. $line
					. "</tbody></table></div><table class='imt'><tbody>";
				}
			}
		}

	elsif ($$inATableR)
		{
		# Apply background color to the row.
		$tdPos = index($line, "<tr");
		if ($tdPos >= 0)
			{
			my $appliedClass = substr($bqClass, 0, 2);
			$appliedClass .= '_tr';    # Typ bq_tr
			if (index($line, "<tr class=") == $tdPos)
				{
				my $beforeTr = substr($line, 0, $tdPos + 11);
				my $afterTr  = substr($line, $tdPos + 11);
				$line = $beforeTr . "$appliedClass " . $afterTr;
				}
			else
				{
				my $beforeTr = substr($line, 0, $tdPos + 3);
				my $afterTr  = substr($line, $tdPos + 3);
				$line = $beforeTr . " class='$appliedClass'" . $afterTr;
				}
			}
		}
	$$txtR = $line;
}

sub LoadFromEditor {
	my ($filePath, $contentsR, $octetsR) = @_;
	my $result = 0;

	# Retrieve a list of port numbers for the Editor service.
	# Try each in turn until file contents for $filePath are found, or return 0;
	my @editorPorts;
	my $editorShortName = CVal('EDITORSHORTNAME');
	GetAllPortsForService($editorShortName, \@editorPorts);
	my $numEditorPorts = @editorPorts;

	if ($numEditorPorts == 0)
		{
		# TEST ONLY
		#print("No ports for Editor!\n");
		return ($result);
		}
	else
		{
		# TEST ONLY
		#print("Num ports: $numEditorPorts, first is $editorPorts[0]\n");
		}

	for (my $i = 0 ; $i < $numEditorPorts ; ++$i)
		{
		if (GetContentFromEditor($filePath, $editorShortName, \@editorPorts, $octetsR))
			{
			$result = 1;
			last;
			}
		}

	return ($result);
}

sub GetContentFromEditor {
	my ($filePath, $editorShortName, $editorPortsA, $octetsR) = @_;
	my $result   = 0;
	my $numPorts = @$editorPortsA;
	for (my $i = 0 ; $i < $numPorts ; ++$i)
		{
		my $port = $editorPortsA->[$i];
		if (GetContentFromOneEditorInstance($filePath, $editorShortName, $port, $octetsR))
			{
			$result = 1;
			last;
			}
		}
	return ($result);
}

sub GetContentFromOneEditorInstance {
	my ($filePath, $editorShortName, $port, $octetsR) = @_;
	my $result = 0;

	$filePath = uri_escape_utf8($filePath);

	my $serverAddress = ServerAddress();

	my $remote = IO::Socket::INET->new(
		Proto    => 'tcp',              # protocol
		PeerAddr => "$serverAddress",
		PeerPort => "$port"
	) or (return ($result));

	print $remote "GET /?req=getcachedcontents&file=" . $filePath . " HTTP/1.1\n\n";

	my $collectingResults = 0;
	my @lines;
	my $line = <$remote>;
	while (defined($line))
		{
		if ($collectingResults)
			{
			chomp($line);
			push @lines, $line;
			#$contents .= $line;
			#print("$line");
			}

		if (!$collectingResults && $line =~ m!^\s*$!)
			{
			$collectingResults = 1;
			}

		$line = <$remote>;
		}
	close $remote;

	my $numLines = @lines;
	if ($numLines == 0 || ($numLines == 1 && $lines[0] eq ' '))
		{
		return ($result);
		}

	my $contents = join("\n", @lines);
	$contents = decode_utf8($contents);
	$$octetsR = $contents;
	$result   = 1;

	return ($result);
}

sub DelimitMathJaxLines {
	my ($lines_A, $numLines) = @_;

	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		if ($lines_A->[$i] eq '$$' || $lines_A->[$i] eq '\[')
			{
			my $startDelim = '';
			my $endDelim   = '';
			if ($lines_A->[$i] eq '$$')
				{
				$startDelim = '$$';
				$endDelim   = '$$';
				}
			else
				{
				$startDelim = '\[';
				$endDelim   = '\]';
				}

			# Put a delimiter at end of current line, and keep looking through
			# following lines, putting start and end delimiters on each line,
			# until an end delimiter is seen (put a start delim but not
			# an end delim on that line).
			$lines_A->[$i] .= $endDelim;
			++$i;

			while ($i < $numLines && index($lines_A->[$i], $endDelim) < 0)
				{
				$lines_A->[$i] = $startDelim . $lines_A->[$i] . $endDelim;
				++$i;
				}
			# We're on the last line of the math, add a start delimiter.
			if ($i < $numLines)
				{
				$lines_A->[$i] = $startDelim . $lines_A->[$i];
				}
			}
		}
}

{ ##### git diff HEAD changed lines for .txt Views, array for JavaScript
my @DiffChangedLinesForJS;
my @LineNumberForCorrection;
my @Adjustment;
my %LineNumberIsInHtmlOrFootnote;
my @CorrectedLineNumbers;
my @CorrectedLineTypes;
my %FootnoteLineAttributes;
my %ThisIsADiffLineNumber;

my @changedLines;
my @lineTypes;

sub InitDiffChangedLinesForJSAndFootnoteTracking {
	@DiffChangedLinesForJS  = ();
	%FootnoteLineAttributes = ();
	%ThisIsADiffLineNumber  = ();
	@changedLines           = ();
}

sub JsDiffChangedLinesEntry {
	my $result = "";

	my $numEntries = @DiffChangedLinesForJS;
	if ($numEntries)
		{
		for (my $i = 0 ; $i < $numEntries ; ++$i)
			{
			if (!defined($DiffChangedLinesForJS[$i]))
				{
				$DiffChangedLinesForJS[$i] = '';
				}
			$DiffChangedLinesForJS[$i] = "'$DiffChangedLinesForJS[$i]'";
			}
		$result = join(",", @DiffChangedLinesForJS);
		}

	return ($result);
}

sub MarkBodyGitDiff {
	my ($lineR, $lineNum) = @_;
	if (defined($ThisIsADiffLineNumber{$lineNum}))
		{
		my $diffMouseHandlers =
"onclick='diffMarkerClicked(event)' onmouseover='overDiffMarker(event)' onmouseout='outOfDiffMarker(event)'";
		my $lineType = $ThisIsADiffLineNumber{$lineNum};
		my $spacer   = '';
		if ($lineNum < 10)
			{
			$spacer = '   ';
			}
		elsif ($lineNum < 100)
			{
			$spacer = '  ';
			}
		elsif ($lineNum < 1000)
			{
			$spacer = ' ';
			}

		if ($lineType eq 'N')    # New/changed
			{
			$$lineR =~
s!<td\s+n=['"](\d+)['"]!<td n='$1$spacer|' $diffMouseHandlers class='diffRowGutterMarker'!;
			# AppendToTextFileWide("C:/perlprogs/IntraMine/temp/DiffNew.txt",
			# 	"$linesA->[$correctedI]\n");
			}
		elsif ($lineType eq 'D')    # Deleted
			{
			$$lineR =~
s!<td\s+n=['"](\d+)['"]!<td n='$1$spacer▶' $diffMouseHandlers class='diffRowGutterMarker'!;
			}
		}
}

sub MakeMathJaxFirstLine {
	my ($lineR, $lineNum, $lastLine) = @_;
	my $divClass          = '';
	my $diffMouseHandlers = '';
	if (AtLeastOneLineHasChanged($lineNum, $lastLine))
		{
		$divClass = 'mathJaxWrapper diffGutterMarkerMathJax';
		$diffMouseHandlers =
" onclick='nonBodyMarkerClicked(event)' onmouseover='overNonBodyMarker(event)' onmouseout='outOfNonBodyMarker(event)'";
		}
	else
		{
		$divClass = 'mathJaxWrapper';
		}

	if ($lineNum == $lastLine)    # single line
		{
		my $rowID = 'R' . $lineNum;
		$$lineR =
			  "<tr id='$rowID'><td n='$lineNum'></td><td>"
			. "<div class='$divClass' data-first-line='$lineNum' data-last-line='$lineNum'$diffMouseHandlers>"
			. $$lineR
			. "</div></td></tr>";
		}
	else
		{
		$$lineR =~
s!<div class='mathJaxWrapper'>!<div class='$divClass' data-first-line='$lineNum' data-last-line='$lastLine'$diffMouseHandlers>!;
		}
}

sub DoGitDiffsForTextView {
	my ($linesA, $filePath) = @_;
	my $numLines = @$linesA;
	@changedLines         = (0) x ($numLines + 1);
	@lineTypes            = (0) x ($numLines + 1);
	@CorrectedLineNumbers = ();
	@CorrectedLineTypes   = ();
	my $diffMouseHandlers =
"onclick='diffMarkerClicked(event)' onmouseover='overDiffMarker(event)' onmouseout='outOfDiffMarker(event)'";

	# TEST ONLY
	#print("\$numLines: |$numLines|\n");

	my $haveChangedLines = GetChangedLinesArray($filePath);
	if ($haveChangedLines)
		{
		my $numChangedLines = @CorrectedLineNumbers;
		for (my $i = 0 ; $i < $numChangedLines ; ++$i)
			{
			my $correctedNumber   = $CorrectedLineNumbers[$i];
			my $correctedLineType = $CorrectedLineTypes[$i];
			my $correctedI        = $correctedNumber - 1;
			if ($correctedI >= 0 && ($correctedLineType eq 'N' || $correctedLineType eq 'D'))
				{
				while (index($linesA->[$correctedI], 'shrunkrow') > 0
					&& $linesA->[$correctedI] =~ m!<tr\s+class\=['"]shrunkrow['"]>!)
					{
					--$correctedI;
					}
				if ($correctedI < 0)
					{
					$correctedI = 0;
					}

				my $spacer = '';
				if ($correctedNumber < 10)
					{
					$spacer = '   ';
					}
				elsif ($correctedNumber < 100)
					{
					$spacer = '  ';
					}
				elsif ($correctedNumber < 1000)
					{
					$spacer = ' ';
					}

				if ($correctedLineType eq 'N')    # New/changed
					{
					$linesA->[$correctedI] =~
						s!<td\s+n=['"](\d+)['"]!<td n='$1$spacer|' $diffMouseHandlers!;
					# AppendToTextFileWide("C:/perlprogs/IntraMine/temp/DiffNew.txt",
					# 	"$linesA->[$correctedI]\n");
					}
				elsif ($correctedLineType eq 'D')    # Deleted
					{
					$linesA->[$correctedI] =~
						s!<td\s+n=['"](\d+)['"]!<td n='$1$spacer▶' $diffMouseHandlers!;
					}
				}
			}
		}
}

sub ChangedLine {
	my ($ln) = @_;
	my $result =
		(defined($changedLines[$ln]) && $changedLines[$ln] ne '' && $changedLines[$ln] > 0);
	return ($result);
}

sub GetChangedLinesArray {
	my ($path) = @_;
	my $haveChanges = 0;
	$path =~ s!\\!/!g;
	# This is important, git relative path is cAsE sEnsITiVe (true).
	my $properPath = Win32::GetLongPathName($path);
	if (defined($properPath) && $properPath ne '')
		{
		$path = $properPath;
		}
	$path =~ s!\\!/!g;
	my $gitDir = GetGitDirectoryFromPath($path);
	if ($gitDir eq "")
		{
		return;
		}

	my $relativePath = substr($path, length($gitDir) + 1);
	chdir($gitDir);
	# Adding --unified=0 to suppress context, we just want line numbers.
	my $gitCmd = "git diff HEAD --unified=0 -- \"$relativePath\" 2>NUL";
	# Call git for a list of differences between current saved version
	# and last committed version. Note git might not even be installed.
	my $diffs = `$gitCmd`;

	if ($diffs ne '')
		{
		my @changedLineNumbers;
		my @lineTypes;
		GetLineNumbersForChangedLines($diffs, \@changedLineNumbers, \@lineTypes);
		my $numLineNumbers = @changedLineNumbers;
		if ($numLineNumbers)
			{
			# Fill @DiffChangedLinesForJS with zeroes.
			@DiffChangedLinesForJS = @changedLines;
			$haveChanges           = 1;
			for (my $i = 0 ; $i < $numLineNumbers ; ++$i)
				{
				my $unCorrectedLineNumber = $changedLineNumbers[$i];
				$changedLines[$unCorrectedLineNumber] = $changedLineNumbers[$i];
				$lineTypes[$unCorrectedLineNumber]    = $lineTypes[$i];
				my $correctedLineNumber = CorrectedLineNumber($unCorrectedLineNumber);
				if ($correctedLineNumber > 0)
					{
					push @CorrectedLineNumbers, $correctedLineNumber;
					push @CorrectedLineTypes,   $lineTypes[$i];
					}
				$DiffChangedLinesForJS[$unCorrectedLineNumber] =
					$lineTypes[$i] . $unCorrectedLineNumber;
				$ThisIsADiffLineNumber{$unCorrectedLineNumber} = $lineTypes[$i];
				}
			}
		}

	return ($haveChanges);
}

sub InitLineNumberCorrections {
	@LineNumberForCorrection      = ();
	@Adjustment                   = ();
	%LineNumberIsInHtmlOrFootnote = ();
}

sub RememberLineNumberCorrecton {
	my ($lineI, $unadjustedLineNumber, $adjustment) = @_;
	push @LineNumberForCorrection, $unadjustedLineNumber;
	push @Adjustment,              $adjustment;
	my $lineNum     = $lineI + 1;
	my $lastLineNum = $lineNum + $adjustment - 1;
	for (my $i = $lineNum ; $i <= $lastLineNum ; ++$i)
		{
		$LineNumberIsInHtmlOrFootnote{$i} = 1;
		}
}

sub UncorrectedLineNumberIsInHTMLorFootnote {
	my ($lineNumber) = @_;
	my $correctedLN  = CorrectedLineNumber($lineNumber);
	my $result       = (defined($LineNumberIsInHtmlOrFootnote{$correctedLN})) ? 1 : 0;
	return ($result);
}

sub CorrectedLineIndex {
	my ($uncorrectedI) = @_;
	my $correctedI     = $uncorrectedI;
	my $numCorrections = @LineNumberForCorrection;
	if ($numCorrections)
		{
		my $wantedLineNumber = $uncorrectedI + 1;
		my $corrIdx          = 0;
		while ($LineNumberForCorrection[$corrIdx] < $wantedLineNumber)
			{
			$correctedI -= $Adjustment[$corrIdx] - 1;
			++$corrIdx;
			}
		}
	if ($correctedI < 0)
		{
		$correctedI = 0;
		}
	return ($correctedI);
}

sub CorrectedLineNumber {
	my ($unCorrectedLineNumber) = @_;

	my $correctedLineNumber = $unCorrectedLineNumber;
	my $corrIdx             = 0;
	while (defined($LineNumberForCorrection[$corrIdx])
		&& $LineNumberForCorrection[$corrIdx] < $unCorrectedLineNumber)
		{
		if (   $unCorrectedLineNumber >= $LineNumberForCorrection[$corrIdx]
			&& $unCorrectedLineNumber <= $LineNumberForCorrection[$corrIdx] + $Adjustment[$corrIdx])
			{
			return (-1);
			}
		$correctedLineNumber -= $Adjustment[$corrIdx] - 1;
		++$corrIdx;
		}
	if ($correctedLineNumber < 1)
		{
		$correctedLineNumber = 1;
		}

	if (defined($LineNumberIsInHtmlOrFootnote{$correctedLineNumber}))
		{
		$correctedLineNumber = -1;
		}

	return ($correctedLineNumber);
}

sub RememberFootnoteLines {
	my ($key, $firstLine, $lastLine) = @_;
	$FootnoteLineAttributes{$key} = " data-first-line='$firstLine' data-last-line='$lastLine'";
}

sub FootnoteLineNumbers {
	my ($key) = @_;
	my $result = (defined($FootnoteLineAttributes{$key})) ? $FootnoteLineAttributes{$key} : '';
	return ($result);
}

sub AtLeastOneLineHasChanged {
	my ($firstLineNumber, $lastLineNumber) = @_;
	my $result = 0;

	for (my $testNum = $firstLineNumber ; $testNum <= $lastLineNumber ; ++$testNum)
		{
		if (defined($ThisIsADiffLineNumber{$testNum}))
			{
			$result = 1;
			last;
			}
		}

	return ($result);
}

sub ReloadDiffs {
	my ($obj, $formH, $peeraddress) = @_;
	my $result = ' ';

	my $filePath = (defined($formH->{'FULLPATH'})) ? $formH->{'FULLPATH'} : '';
	if ($filePath eq '')
		{
		return ($result);
		}

	my @diffChangedLinesForJS;
	my $haveChangedLines = GetChangedLinesAndTypesForReload($filePath, \@diffChangedLinesForJS);

	if ($haveChangedLines)
		{
		$result = join(',', @diffChangedLinesForJS);
		}

	return ($result);
}

# NOTE @$diffChangedLinesForJSA is sparse, contains only entries for changed lines.
sub GetChangedLinesAndTypesForReload {
	my ($path, $diffChangedLinesForJSA) = @_;
	my $haveChanges = 0;
	$path =~ s!\\!/!g;
	# This is important, git relative path is cAsE sEnsITiVe (true).
	my $properPath = Win32::GetLongPathName($path);
	if (defined($properPath) && $properPath ne '')
		{
		$path = $properPath;
		}
	$path =~ s!\\!/!g;
	my $gitDir = GetGitDirectoryFromPath($path);
	if ($gitDir eq "")
		{
		return (0);
		}

	my $relativePath = substr($path, length($gitDir) + 1);
	chdir($gitDir);
	# Adding --unified=0 to suppress context, we just want line numbers.
	my $gitCmd = "git diff HEAD --unified=0 -- \"$relativePath\" 2>NUL";

	# Call git for a list of differences between current saved version
	# and last committed version. Note git might not even be installed.
	my $diffs = `$gitCmd`;

	if ($diffs ne '')
		{
		my @changedLineNumbers;
		my @lineTypes;
		GetLineNumbersForChangedLines($diffs, \@changedLineNumbers, \@lineTypes);
		my $numLineNumbers = @changedLineNumbers;
		if ($numLineNumbers)
			{
			$haveChanges = 1;
			for (my $i = 0 ; $i < $numLineNumbers ; ++$i)
				{
				push @{$diffChangedLinesForJSA}, $lineTypes[$i] . $changedLineNumbers[$i];
				}
			}
		}

	return ($haveChanges);
}

# Fill $changedLineNumsArr with line numbers, 1 based.
# These are used to place gutter markers down the left side of the text,
# and put scroll bar markers over on the right.
# A corresponding diff type is place in $lineTypesArr:
# N: new/changed
# D: deleted
# C: context
# Revised, context lines are not included in $diffs thanks to --unified=0 in the git call.
sub GetLineNumbersForChangedLines {
	my ($diffs, $changedLineNumsArr, $lineTypesArr) = @_;
	my @lines    = split(/\n/, $diffs);
	my $numLines = @lines;

	my $atatLineStart         = -1;
	my $previousAtatLineStart = -1;
	#my $left = -1;
	my $right                  = -1;
	my $deletedRight           = -2;
	my $plusSeen               = 0;
	my $negSeen                = 0;
	my $lastDeleteNumberPushed = -1;

	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		my $line = $lines[$i];

		if (
			index($line, '@@') == 0
			&& (   $line =~ m!^@@\s+\-(\d+),\d+\s+\+(\d+),(\d+)!
				|| $line =~ m!^@@\s+\-(\d+),\d+\s+\+(\d+)!
				|| $line =~ m!^@@\s+\-(\d+)\s+\+(\d+)!)
			)
			{
			$right = $2;
			if ($right == 0)
				{
				$right = 1;
				}
			$atatLineStart = $right;
			$plusSeen      = 0;
			$negSeen       = 0;

			$previousAtatLineStart = $atatLineStart;
			}
		elsif ($atatLineStart >= 0)
			{
			if (index($line, '+') == 0)
				{
				# If we just pushed a Delete for the same line number then
				# it's a Changed line: pop the Delete.
				if ($right eq $deletedRight)
					{
					pop(@$changedLineNumsArr);
					pop(@$lineTypesArr);
					}

				push @$changedLineNumsArr, $right;
				push @$lineTypesArr,       'N';
				$plusSeen = 1;
				++$right;
				}
			elsif (index($line, '-') == 0)
				{
				if ($lastDeleteNumberPushed != $right)
					{
					push @$changedLineNumsArr, $right;
					push @$lineTypesArr,       'D';
					$deletedRight = $right;
					}
				$lastDeleteNumberPushed = $right;
				$negSeen                = 1;
				}
			}
		}
}

# TEST ONLY
sub DumpCorrections {
	my $numCorrections = @LineNumberForCorrection;
	if ($numCorrections)
		{
		for (my $i = 0 ; $i < $numCorrections ; ++$i)
			{
			my $entry = "$LineNumberForCorrection[$i], $Adjustment[$i]\n";
			AppendToTextFileWide("C:/perlprogs/IntraMine/temp/LineNumberCorrections.txt", $entry);
			}
		}
}

}    ##### git diff HEAD changed lines for .txt Views, array for JavaScript

sub GetGitDirectoryFromPath {
	my ($filePath) = @_;
	my $copyPath   = $filePath;
	my $result     = '';
	$copyPath =~ s!\\!/!g;
	my $slashPos = rindex($filePath, "/");
	while ($slashPos > 0)
		{
		my $testDir = substr($filePath, 0, $slashPos + 1) . '.git';
		if (FileOrDirExistsWide($testDir) == 2)
			{
			$result = substr($filePath, 0, $slashPos);
			last;
			}
		$slashPos = rindex($filePath, "/", $slashPos - 1);
		}

	return ($result);
}

{ ##### HTML hash and footnotes
# Text (Gloss) only, id inline HTML blocks and replace with fairly unique keys.
# Based on Text::MultiMarkdown's _HashHTMLBlocks();
my %g_html_blocks;
my %footnotes;
my %popupFootnotes;
my %newIdForOld;
my %referenceSeen;    # defined if a reference id has already been seen

# Requirement for '!' at beginning of line has been optinally removed to conform with GFM.
sub ReplaceHTMLAndFootnoteswithKeys {
	my ($text) = @_;
	my $textLen = length($text);

	%g_html_blocks  = ();
	%footnotes      = ();
	%popupFootnotes = ();
	%newIdForOld    = ();
	%referenceSeen  = ();
	my $block_tags_a =
qr/p|div|h[1-6]|blockquote|pre|table|dl|ol|ul|script|noscript|form|fieldset|iframe|math|ins|del/;
	my $index = 1;

	# Look for nested blocks, e.g.:
	# 	!<div>
	# 		<div>
	# 		tags for inner block must be indented.
	# 		</div>
	# 	</div>
	#
	# See "Gloss.html#Inline HTML" for details.
	if (!$RequireBangForHTML)
		{
		$text =~ s{
				^						# start of line  (with /m)
				(						# save in $1
					<($block_tags_a)	# start tag = $2
					\b					# word break
					(.*\n)*?			# any number of lines, minimally matching
					</\2>				# the matching end tag
					[ \t]*				# trailing spaces/tabs
					(?=\n+|\Z)			# followed by a newline or end of document
				)
			}{
				my $key = 'XXHHXX' . $index++;
				$g_html_blocks{$key} = $1;
				my $nr_of_lines = $1 =~ tr/\n//;
				++$nr_of_lines; # num lines == num newlines + 1
				# Return key with number of lines in original appended
				# so we can adjust Viewer line count to match Editor.
				$key . 'XLX' . $nr_of_lines;
			}egmx;
		}
	else
		{
		my $htmlStart = qr/!/;    # If inline HTML must start with a !
		$text =~ s{
				^						# start of line  (with /m)
				$htmlStart				# inline HTML marker start char
				(						# save in $1
					<($block_tags_a)	# start tag = $2
					\b					# word break
					(.*\n)*?			# any number of lines, minimally matching
					</\2>				# the matching end tag
					[ \t]*				# trailing spaces/tabs
					(?=\n+|\Z)			# followed by a newline or end of document
				)
			}{
				my $key = 'XXHHXX' . $index++;
				$g_html_blocks{$key} = $1;
				my $nr_of_lines = $1 =~ tr/\n//;
				++$nr_of_lines; # num lines == num newlines + 1
				# Return key with number of lines in original appended
				# so we can adjust Viewer line count to match Editor.
				$key . 'XLX' . $nr_of_lines;
			}egmx;
		}

	# Also pick up backticked mermaid diagrams, ```mermaid\n...\n```.
	$text =~ s{
		^(```mermaid\n
		(.*\n)*?			# any number of lines, minimally matching
		```
		[ \t]*				# trailing spaces/tabs
		(?=\n+|\Z)			# followed by a newline or end of document
		)
		}{
		my $key = 'XXHHXX' . $index++;
		$g_html_blocks{$key} = $1;
		my $nr_of_lines = $1 =~ tr/\n//;
		++$nr_of_lines; # num lines == num newlines + 1
		$key . 'XLX' . $nr_of_lines;
		}egmx;

	# Pick up footnote text, put in link to where footnote will be mentioned.
	$index = 1;
	$text =~ s{
				^						# start of line  (with /m)
				(						# save in $1
				\[\^					# standard [^ starting a footnote
				(\w+)					# footnote id, $2
				]:						# close id plus colon
				.*?\n					# Remainder of first line
				(^.+?(\n|$))* 			# following lines, must not be empty
				)
	}{
		my $note = $1;
		my $idProper = $2;
		my $nr_of_lines = $note =~ tr/\n//;
		++$nr_of_lines;
		my $key = 'XXFNXX' . $idProper . 'XLX' . $nr_of_lines . 'XINDX' . $index++;
		
		my $backLink = "<a href=\"#fnref_BACKREF_\" onclick=\"scrollBackToFootnoteRef(this); return(false);\"" . " class=\"footnote-backref\">↩</a>";
		chomp($note);
		$popupFootnotes{'XXFNPXX' . $idProper} = $note;
		# Add a blank line if it looks like a toothpick [caption] ends the note.
		# Otherwise the footnote backref doesn't show.
		# (How's that for attention to detail? Took me two hours to figure this one out.)
		if ($note =~ m!\]\s*$!)
			{
			$note .= "\n ";
			}
		$footnotes{$key} = "<div id='fn$idProper'>" . $note . ' ' . $backLink . "</div>";
		$key;
	}egmx;

	return ($text);
}

# Text (Gloss) only, replace HTML keys with orginal inline HTML.
# Everything in Gloss is in a <table> EXCEPT the inline HTML,
# so that's why we end a table and start a new table. Mostly.
# Footnote keys are not in the text, for them we notice a
# footnote reference such as [^27] and look for key fn27;
sub ReplaceKeysWithHTMLAndFootnotes {
	my ($linesA, $numLines, $filePath) = @_;
	my $previousLineForChunk = -1;
	my $footIndex            = 1;
	my $newIndex             = 1;
	my $includeMermaid       = 0;

	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		# Inline HTML. Either a key by itself on the line or a key in a <td> cell by itself.
		my $key                = '';
		my $lineAttributes     = '';
		my $gitDiffMarkerClass = '';    #' diffGutterMarker';
		my $diffMouseHandlers  = '';
		if (
			   (index($linesA->[$i], 'XXHHXX') == 0)
			|| (index($linesA->[$i], 'XXHHXX') > 0 && $linesA->[$i] =~ m!XXHHXX\d+XLX\d+</td></tr>!)
			)
			{

			my $lpos = -1;
			if (($lpos = index($linesA->[$i], 'XLX')) > 0)
				{
				my $hhPos = index($linesA->[$i], 'XXHHXX');
				$key  = substr($linesA->[$i], $hhPos, $lpos - $hhPos);
				$lpos = -1;
				if (($lpos = index($linesA->[$i], ' data')) > 0)
					{
					# Eg data-first-line="70" data-last-line="72"
					$lineAttributes = substr($linesA->[$i], $lpos);
					if ($lineAttributes =~
						m!data-first-line=['"](\d+)['"]\s+data-last-line=['"](\d+)['"]!)
						{
						my $firstLineNumber = $1;
						my $lastLineNumber  = $2;
						if (AtLeastOneLineHasChanged($firstLineNumber, $lastLineNumber))
							{
							$gitDiffMarkerClass = ' diffGutterMarker';
							$diffMouseHandlers =
" onclick='nonBodyMarkerClicked(event)' onmouseover='overNonBodyMarker(event)' onmouseout='outOfNonBodyMarker(event)'";
							}
						}
					}
				}
			}

		if (defined($g_html_blocks{$key}))
			{
			my $putEndTable   = 1;
			my $putStartTable = 1;
			my $rep           = $g_html_blocks{$key};

			if ($g_html_blocks{$key} =~ m!^<div\s+class\=['"]mermaid['"]>!)
				{
				$includeMermaid = 1;
				}
			elsif (index($g_html_blocks{$key}, '```mermaid') == 0)
				{
				# Convert backticks to div.
				$rep =~ s!^```mermaid!<div class\="mermaid">!;
				$rep =~ s!```$!</div>!;
				$includeMermaid = 1;
				}

			# Check for a preceding chunk.
			if ($i == $previousLineForChunk + 1)
				{
				$putEndTable = 0;
				}

			# Check for a following chunk.
			if (   $i < $numLines - 1
				&& index($linesA->[$i + 1], 'XXHHXX') == 0
				&& index($linesA->[$i + 1], 'XLX') > 0)
				{
				$putStartTable = 0;
				}

			if ($putEndTable && $putStartTable)
				{
				$linesA->[$i] =
"</table><div class='rawHTML$gitDiffMarkerClass'$lineAttributes$diffMouseHandlers>"
					. $rep
					. "</div><table class='imt'>";
				}
			elsif (!$putEndTable && !$putStartTable)
				{
				$linesA->[$i] =
					  "<div class='rawHTML$gitDiffMarkerClass'$lineAttributes$diffMouseHandlers>"
					. $rep
					. "</div>";
				}
			elsif (!$putEndTable)
				{
				$linesA->[$i] =
					  "<div class='rawHTML$gitDiffMarkerClass'$lineAttributes$diffMouseHandlers>"
					. $rep
					. "</div><table class='imt'>";
				}
			elsif (!$putStartTable)    # possibly redundant:)
				{
				$linesA->[$i] =
"</table><div class='rawHTML$gitDiffMarkerClass'$lineAttributes$diffMouseHandlers>"
					. $rep
					. "</div>";
				}

			$previousLineForChunk = $i;
			}

		# Footnote references. Skip refs with no actual corresponding footnote.
		if (index($linesA->[$i], '[^') >= 0)    # footnote ref if it's [^stuff]no colon
			{
			$linesA->[$i] =~ s{
				(\[\^(\w+)](?=[^:]|$))
				}{
					if (defined($popupFootnotes{'XXFNPXX' . $2}))
						{
						if (!defined($referenceSeen{$2}))
							{
							$referenceSeen{$2} = 1;
							$newIndex = $footIndex++;
							$newIdForOld{$2} = $newIndex;
							}
						else
							{
							$referenceSeen{$2} += 1;
							$newIndex = $newIdForOld{$2};
							}
						my $noteId = 'fn' . $newIndex;
						my $refLineNumber = LineNumberFromRowText($linesA->[$i]);
						my $matchStartPos = $-[0];
						my $isFootnote = 1;
						if ($matchStartPos > 0)
							{
							my $beforeChar = substr($linesA->[$i], $matchStartPos - 1, 1);
							if ($beforeChar eq ' ' || $beforeChar eq "\t")
								{
								$isFootnote = 0; # Counts as a citation, no <sup>
								}
							}
						my $supStart = ($isFootnote) ? "<sup class='footenoteref'>": '<cite>';
						my $supEnd = ($isFootnote) ? "</sup>": '</cite>';
						my $refID = 'fnref' . $newIndex . '_' . $referenceSeen{$2};
						"$supStart<a href='#fn$newIndex' onclick=\"scrollToFootnote('$noteId', '$refLineNumber')\"  id='$refID'" . GlossedPopupForFootnote($2, $newIndex, $filePath, $includeMermaid) . ">\[$newIndex]</a>$supEnd";
						}
					else
						{
						$1;
						}
				}egx;
			}
		}

	# Restore footnotes at bottom. They have been removed from the text where defined.
	# Unreferenced footnotes/citations are not included in the output.
	my $numFootnotes = keys %footnotes;
	if ($numFootnotes)
		{
		push(@{$linesA}, "\n");
		push(@{$linesA}, "</table>");
		push(@{$linesA}, "<hr>");
		push(@{$linesA}, "<div class='allfootnotes'>\n");
		foreach my $key (sort {FootnoteIndexComp($a, $b)} keys %footnotes)
			{
			my $isReferenced = 0;
			if ($key =~ m!XXFNXX(\w+?)XLX!)
				{
				my $idProper = $1;
				if (defined($newIdForOld{$idProper}))
					{
					$isReferenced = 1;
					}
				}

			if ($isReferenced)
				{
				my $footnote = $footnotes{$key};
				$footnote = GlossedFootnote($key, $footnote, $filePath, $includeMermaid);
				push(@{$linesA}, $footnote);
				}
			}
		push(@{$linesA}, "\n</div>\n<table class='imt'>");
		}

	%g_html_blocks  = ();
	%footnotes      = ();
	%popupFootnotes = ();
	%newIdForOld    = ();
	%referenceSeen  = ();

	return ($includeMermaid);
}


sub ReplaceKeysWithHTMLInsideFootnotes {
	my ($linesA, $numLines, $includeMermaid) = @_;
	$includeMermaid ||= 0;
	my $previousLineForChunk = -1;

	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		# Inline HTML.
		my $key  = '';
		my $hpos = -1;
		if (($hpos = index($linesA->[$i], 'XXHHXX')) >= 0)
			{
			my $lpos = -1;
			if (($lpos = index($linesA->[$i], 'XLX')) > $hpos)
				{
				$key = substr($linesA->[$i], $hpos, $lpos - $hpos);
				}
			}

		if (defined($g_html_blocks{$key}))
			{

			my $putEndTable   = 1;
			my $putStartTable = 1;
			if (index($g_html_blocks{$key}, '```mermaid') == 0)
				{
				# Convert backticks to div.
				$g_html_blocks{$key} =~ s!^```mermaid!<div class\="mermaid">!;
				$g_html_blocks{$key} =~ s!```$!</div>!;
				}

			my $rep = $g_html_blocks{$key};
			if ($rep =~ m!<div class\="mermaid">!)
				{
				$rep =~ s!<div class\="mermaid">!XXSTART_MERMAIDXX!;
				$rep =~ s!</div>!XXEND_MERMAIDXX!;
				}

			# Check for a preceding chunk.
			if ($i == $previousLineForChunk + 1)
				{
				$putEndTable = 0;
				}

			# Check for a following chunk.
			if (   $i < $numLines - 1
				&& index($linesA->[$i + 1], 'XXHHXX') >= 0
				&& index($linesA->[$i + 1], 'XLX') > 0)
				{
				$putStartTable = 0;
				}

			# Pull out any trailing back reference anchor
			my $backRef = '';
			if ($linesA->[$i] =~
				m!(\s*(<|&#60;)a\s+href=["']#fnref[^"']+["']\s+onclick.+?(<|&#60;)/a>)!)
				{
				$backRef = $1;
				$linesA->[$i] =~
					s!(\s*(<|&#60;)a\s+href=["']#fnref[^"']+["']\s+onclick.+?(<|&#60;)/a>)!!;
				}
			if ($putEndTable && $putStartTable)
				{
				$linesA->[$i] =
					"</table><div class='rawHTML'>" . $rep . $backRef . "</div><table class='imt'>";
				}
			elsif (!$putEndTable && !$putStartTable)
				{
				$linesA->[$i] = "<div class='rawHTML'>" . $rep . $backRef . "</div>";
				}
			elsif (!$putEndTable)
				{
				$linesA->[$i] =
					"<div class='rawHTML'>" . $rep . $backRef . "</div><table class='imt'>";
				}
			elsif (!$putStartTable)    # possibly redundant:)
				{
				$linesA->[$i] = "</table><div class='rawHTML'>" . $rep . $backRef . "</div>";
				}

			$previousLineForChunk = $i;
			}
		}
}

# Used to skip user-entered instances of XXHHXX... at a line start.
sub InlineHTMLKeyIsDefined {
	my ($key) = @_;
	my $result = defined($g_html_blocks{$key}) ? 1 : 0;
	return ($result);
}

sub FootNoteIsDefined {
	my ($key) = @_;
	my $result = defined($footnotes{$key}) ? 1 : 0;
	return ($result);
}

sub GlossedFootnote {
	my ($key, $footnote, $filePath, $includeMermaid) = @_;
	my @footnoteLines = split(/\n/, $footnote);
	my $oldIndex      = '';
	my $newIndex      = '';

	# Find new index for footnote. Footnotes are renumbered to
	# be in sequence, according to sequence of footnote references
	# in the body text.
	if ($footnoteLines[0] =~ m!id=\'fn(\w+)!)
		{
		$oldIndex = $1;
		if (defined($newIdForOld{$oldIndex}))
			{
			$newIndex = $newIdForOld{$oldIndex};
			}
		else
			{
			$newIndex = $oldIndex;
			}
		}

	my $footLineNumbers    = FootnoteLineNumbers($key);
	my $gitDiffMarkerClass = '';
	if ($footLineNumbers =~ m!data-first-line=['"](\d+)['"]\s+data-last-line=['"](\d+)['"]!)
		{
		my $firstLine      = $1;
		my $lastLine       = $2;
		my $sawChangedLine = 0;

		for (my $ln = $firstLine ; $ln <= $lastLine ; ++$ln)
			{
			if (ChangedLine($ln))
				{
				$gitDiffMarkerClass = " class='diffGutterMarkerForFootnotes'";
				my $diffMouseHandlers =
" onclick='nonBodyMarkerClicked(event)' onmouseover='overNonBodyMarker(event)' onmouseout='outOfNonBodyMarker(event)'";
				$footnoteLines[0] =~
s!<div\s+id=(['"])fn(\w+)['"]>\[\^(\w+)]:!<div$gitDiffMarkerClass$diffMouseHandlers id=$1fn$newIndex$1$footLineNumbers> \*\*$newIndex\*\*\.!;

				$sawChangedLine = 1;
				last;
				}
			}

		if (!$sawChangedLine)
			{
			$footnoteLines[0] =~
s!<div\s+id=(['"])fn(\w+)['"]>\[\^(\w+)]:!<div id=$1fn$newIndex$1>\*\*$newIndex\*\*\.!;
			}
		}
	else
		{
		$footnoteLines[0] =~
			s!<div\s+id=(['"])fn(\w+)['"]>\[\^(\w+)]:!<div id=$1fn$newIndex$1>\*\*$newIndex\*\*\.!;
		}

	# Fix the backref too, on the last line. Look for #fnref_BACKREF_
	my $lastLine = @footnoteLines;
	--$lastLine;
	if ($lastLine >= 0)
		{
		my $refID = '#fnref' . $newIndex . '_' . '1';
		$footnoteLines[$lastLine] =~ s!#fnref_BACKREF_!$refID!;
		}

	$footnote = join("\n", @footnoteLines);
	my $glossedFootnote;
	my $serverAddr    = ServerAddress();
	my $theServerPort = $port_listen;      # Not $server_port;
	my $contextDir    = lc($filePath);
	$contextDir = DirectoryFromPathTS($contextDir);

	Gloss($footnote, $serverAddr, $theServerPort, \$glossedFootnote, 0, $IMAGES_DIR,
		$COMMON_IMAGES_DIR, $contextDir, \&FullPathInContext, \&FullDirectoryPathLite, 0, 1, 0);

	# Ask Linker for additional (FLASH) links.
	AddFlashLinksToFootnote(\$glossedFootnote, $contextDir);

	# Change main port to Viewer port.
	my $srvrIP = ServerAddress();
	$glossedFootnote =~ s!http://$srvrIP:$server_port/!http://$srvrIP:$port_listen/!gi;
	$glossedFootnote =~
		s!http%3A%2F%2F$srvrIP%3A$server_port%2F!http%3A%2F%2F$srvrIP%3A$port_listen%2F!gi;

	# TO DO avoid re-splitting the footnote.
	# Rep inline HTML keys with HTML, preserving the back reference.
	@footnoteLines = split(/\n/, $glossedFootnote);
	my $numLines = @footnoteLines;
	ReplaceKeysWithHTMLInsideFootnotes(\@footnoteLines, $numLines, $includeMermaid);
	# Move backref outside of any table etc.
	if ($numLines)
		{
		if ($footnoteLines[$numLines - 1] =~
			m!(\s*(<|&#60;)a\s+href=["']#fnref[^"']+["']\s+onclick.+?(<|&#60;)/a>)!)
			{
			my $backRef = $1;
			$footnoteLines[$numLines - 1] =~
				s!(\s*(<|&#60;)a\s+href=["']#fnref[^"']+["']\s+onclick.+?(<|&#60;)/a>)!!;
			$footnoteLines[$numLines - 1] = $footnoteLines[$numLines - 1] . $backRef;
			}
		}
	my $foot = join("\n", @footnoteLines);

	# Spurious LF's, stomp them with malice.
	$foot =~ s!\%0A!!gm;

	$foot =~ s!&quot;!"!gm;
	$foot =~ s!&#60;!<!gm;

	return ($foot);
}

sub GlossedPopupForFootnote {
	my ($idProper, $newIndex, $filePath, $includeMermaid) = @_;
	my $gloss = '';

	my $key = 'XXFNPXX' . $idProper;
	if (defined($popupFootnotes{$key}))
		{
		my $footnote = $popupFootnotes{$key};
		$footnote =~ s!^\[\^(\w+)]:!\*\*$newIndex\*\*\.!;
		my $glossedFootnote;
		my $serverAddr    = ServerAddress();
		my $theServerPort = $port_listen;
		my $contextDir    = lc($filePath);
		$contextDir = DirectoryFromPathTS($contextDir);

		# Last argument "2" signals we are in a footnote popup, needed for MathJax.
		Gloss($footnote, $serverAddr, $theServerPort, \$glossedFootnote, 1, $IMAGES_DIR,
			$COMMON_IMAGES_DIR, $contextDir, \&FullPathInContext, \&FullDirectoryPathLite, 1, 2, 0);

		# Ask Linker for additional (FLASH) links.
		my $inFootnotePopup = 1;
		AddFlashLinksToFootnote(\$glossedFootnote, $contextDir, $inFootnotePopup);

		# Change main port to Viewer port.
		my $srvrIP = ServerAddress();
		$glossedFootnote =~ s!http://$srvrIP:$server_port/!http://$srvrIP:$port_listen/!gi;
		$glossedFootnote =~
			s!http%3A%2F%2F$srvrIP%3A$server_port%2F!http%3A%2F%2F$srvrIP%3A$port_listen%2F!gi;


		# TO DO avoid splitting the footnote.
		# Rep inline HTML keys with HTML, preserving the back reference.
		my @footnoteLines = split(/\n/, $glossedFootnote);
		my $numLines      = @footnoteLines;
		ReplaceKeysWithHTMLInsideFootnotes(\@footnoteLines, $numLines, $includeMermaid);
		# Pad out the footnote vertically if it's tiny, to allow easier mousing over (sic).
		if ($numLines < 3)
			{
			push @footnoteLines, "<p></p>";
			unshift @footnoteLines, "<p></p>";
			}

		my $foot = join("\n", @footnoteLines);

		$foot = uri_escape_utf8("<div class='footDiv'>" . $foot . "</div>");

		$gloss = " onmouseover=\"showhint('$foot', this, event, '600px', false, true);\"";
		}

	return ($gloss);
}

# Key: my $key = 'XXFNXX' . $2 . 'XLX' . $nr_of_lines . 'XINDX' . $index++;
# Compare NEW index values to order by new index.
sub FootnoteIndexComp {
	my ($keyA, $keyB) = @_;
	my $indexA = -1;
	my $indexB = -1;
	my $pos    = -1;
	my $rpos   = -1;

	if (   ($pos = index($keyA, 'XXFNXX')) == 0
		&& ($rpos = index($keyA, 'XLX')) > 0)
		{
		my $oldIndex = substr($keyA, $pos + 6, $rpos - $pos - 6);
		if (defined($newIdForOld{$oldIndex}))
			{
			$indexA = $newIdForOld{$oldIndex};
			}
		}

	if (   ($pos = index($keyB, 'XXFNXX')) == 0
		&& ($rpos = index($keyB, 'XLX')) > 0)
		{
		my $oldIndex = substr($keyB, $pos + 6, $rpos - $pos - 6);
		if (defined($newIdForOld{$oldIndex}))
			{
			$indexB = $newIdForOld{$oldIndex};
			}
		}

	return ($indexA <=> $indexB);
}

sub AddFlashLinksToFootnote {
	my ($contentsR, $contextDir, $inFootnotePopup) = @_;

	$inFootnotePopup ||= 0;

	my $linkerShortName = CVal('LINKERSHORTNAME');
	my $linkerPort      = FetchPort($linkerShortName);

	if (index($linkerPort, "***ERROR") == 0)
		{
		# Linker is not reachable.
		return;
		}

	#$$contentsR =~ s!%!%25!g;
	$LinkerArguments{'VISIBLE_TEXT'}      = uri_escape_utf8($$contentsR);
	$LinkerArguments{'IN_FOOTNOTE_POPUP'} = ($inFootnotePopup) ? 1 : 0;

	my $result = RequestLinkMarkupWithPort($linkerPort, \%LinkerArguments);
	#$result =~ s!%25!%!g;
	$result = decode_utf8(uri_unescape($result));
	# nope $result =~ s! !XXSPCEXX!g;
	#$result = uri_unescape_utf8($result); - sub does not exist!?

	if (index($result, '***ERROR') != 0 && $result ne '')
		{
		# TEST ONLY
		#print("AFLTF: |$result|\n");
		#AppendToTextFileWide("C:/perlprogs/IntraMine/temp/AFLTF.txt",
		#	"AFLTF: |$inFootnotePopup||$result}\n");
		$$contentsR = $result;
		}
	else
		{
		# TEST ONLY

		}
}

}    ##### HTML hash and footnotes

sub LineNumberFromRowText {
	my ($text) = @_;
	my $lineNumber = 0;

	if ($text =~ m!<td n=['"](\d+)['"]>!)
		{
		$lineNumber = $1;
		}
	return ($lineNumber);
}

sub AnchorForGlossaryTerm {
	my ($term) = @_;

	$term =~ s!&nbsp;!_!g;
	$term =~ s!['"]!!g;
	$term =~ s!\&#\d+;!!g;    # eg &#9755;
	$term =~ s!\s!_!g;
	$term =~ s!\-!_!g;

	return ($term);
}

# For glossary.txt only, add anchors for defined terms.
sub AddGlossaryAnchor {
	my ($txtR) = @_;

	# Init variables with "Glossary loading" scope.
	my $line = $$txtR;
	my $len  = length($line);

	# Typical line start for defined term:
	# <tr><td n='21'></td><td>Strawberry Perl:
	if ($line =~ m!^(.+?<td>\s*)(.+?[^\\]):(.*)$!)
		#if ($line =~ m!^(.+?<td>\s*)([^:]+)\:(.*)$!)
		{
		my $pre          = $1;
		my $post         = $3;
		my $term         = $2;
		my $originalText = $term;
		$term = lc($term);
		$term =~ s!\*!!g;

		my $anchorText = AnchorForGlossaryTerm($term);
		my $rep        = "<h2 id=\"$anchorText\"><strong>$originalText</strong>:</h2>";
		# Sometimes an escaped colon sneaks into the first paragraph, delete the \.
		$post =~ s!\\:!:!g;

		$$txtR = $pre . $rep . $post;
		}
	# While we're passing by, remove the '\' from '\:'.
	elsif (index($line, "\:") >= 0)
		{
		$$txtR =~ s!\\:!:!g;
		}
}

# Sort @jumpList (above) based on anchor text. Typical @jumpList entry:
# <li class="h2" im-text-ln="41"><a href="#map_network_drive">Map network drive</a></li>
sub TocSort {
	my $result = -1;

	if ($a =~ m!\#([^\>]+)\>!)
		{
		my $aStr = $1;
		if ($b =~ m!\#([^\>]+)\>!)
			{
			my $bStr = $1;
			$result = $aStr cmp $bStr;
			}
		}

	return ($result);
}

# Cook up a class= entry.
# Any one specific class, or indent level class, or ''.
# Leading space is tacked in to make final assembly easier.
sub ClassAttribute {
	my ($specificClass, $indentClass) = @_;
	my $result = '';

	if ($specificClass eq '' && $indentClass eq '')
		{
		return ($result);
		}

	if ($specificClass ne '')
		{
		$result = ' class=';
		my $classes = $specificClass;
		if ($indentClass ne '')
			{
			$classes .= " $indentClass";
			}
		$result .= "'$classes'";
		}
	else    # we have in indent level, no specific class
		{
		$result = " class='$indentClass'";
		}

	return ($result);
}

sub AddEmphasis {
	my ($lineR, $doingPOD) = @_;

	$$lineR =~ s!\&!\&amp;!g;
	$$lineR =~ s!\<!&#60;!g;
	$$lineR =~ s!\&#62;!&gt;!g;

	$$lineR =~ s!\*\!\*(.*?)\*\!\*!<code>$1</code>!g;
	$$lineR =~ s!`([^`]+)`!<code>$1</code>!g;
	$$lineR =~ s!~~([^~]+)~~!<del>$1</del>!g;
	#$$lineR =~ s!~~(.+?)~~!<del>$1</del>!g;
	# For italic and bold, avoid a space or tab as the last character,
	# to prevent bolding "*this, but *this doesn't always" etc.
	$$lineR =~ s!\*\*(.*?[^\s])\*\*!<strong>$1</strong>!g;
	$$lineR =~ s!\*(.*?[^\s\*])\*!<em>$1</em>!g;
	$$lineR =~ s{(?<!\w)___([^\s_](?:.*?_?[^\s_])?)___(?!\w)}{<strong><em>$1</em></strong>}g;
	$$lineR =~ s{(?<!\w)__([^\s_](?:.*?_?[^\s_])?)__(?!\w)}{<strong>$1</strong>}g;
	$$lineR =~ s{(?<!\w)_([^\s_](?:.*?[^\s_])?)_(?!\w)}{<em>$1</em>}g;

	# Somewhat experimental, loosen requirements to just *.+?\S* and **.+?\S**
	#$$lineR =~ s!\*\*(.+?\S)\*\*!<strong>$1</strong>!g;
	#$$lineR =~ s!\*(.+?\S)\*!<em>$1</em>!g;
	## Older more restrictive approach
	#$$lineR =~ s!\*\*([a-zA-Z0-9_. \t',-]+[a-zA-Z0-9_.'-])\*\*!<strong>$1</strong>!g;
	#$$lineR =~ s!\*([a-zA-Z0-9_. \t'",-]+[a-zA-Z0-9_.'"-])\*!<em>$1</em>!g;

	# Some "markdown": make TODO etc prominent.
	# CSS for .textSymbol has font-family: "Segoe UI Symbol", that font has better looking
	# symbols than most others on a std Windows box.
	# Beetle (lady bug): &#128030;
	# Bug: &#128029;
	# Bug (ugly): &#128027;
	# Ant: &#128028;
	# Note: &#9834;
	# Reminder (a bit of string): &#127895;
	# Check mark: &#10003;
	# Heavy check mark: &#10004;
	# Ballot box with check: &#9745;
	# Wrench: &#128295;
	# OK hand sign: &#128076;
	# Hand pointing right: &#9755;
	# Light bulb: &#128161;
	# Smiling face: &#128578; - changed to 😊
	# PEBKAC, ID10T: &#128261;

	if (!$doingPOD)
		{
		$$lineR =~ s!(TODO)!<span class='notabene'>\&#127895;$1</span>!;
		$$lineR =~ s!(REMINDERS?)!<span class='notabene'>\&#127895;$1</span>!;
		$$lineR =~ s!\[?\!?(NOTE)\]?(\W|$)!<span class='notabene'>ℹ️$1</span>$2!;
		$$lineR =~ s!\[?\!?(TIP)\]?(\W|$)!<span class='tipabene'>\&#128161;$1</span>$2!;
		$$lineR =~ s!\[?\!?(IMPORTANT)\]?(\W|$)!<span class='importantabene'>\&#10071;$1</span>$2!;
		$$lineR =~ s!\[?\!?(WARNING)\]?(\W|$)!<span class='warningabene'>\&#9888;$1</span>$2!;
		$$lineR =~ s!\[?\!?(CAUTION)\]?(\W|$)!<span class='cautionabene'>\&#128721;$1</span>$2!;
		$$lineR =~
s!(BUGS?)!<span class='textSymbol' style='color: Crimson;'>\&#128029;</span><span class='notabene'>$1</span>!;
		$$lineR =~ s!^\=\>!<span class='textSymbol' style='color: Green;'>\&#9755;</span>!
			;    # White is \&#9758; but it's hard to see.
		$$lineR =~ s!^( )+\=\>!$1<span class='textSymbol' style='color: Green;'>\&#9755;</span>!;
		$$lineR =~ s!(IDEA\!)!<span class='textSymbol' style='color: Gold;'>\&#128161;</span>$1!;
		$$lineR =~
			s!(FIXED|DONE)!<span class='textSymbolSmall' style='color: Green;'>\&#9745;</span>$1!;
		$$lineR =~ s!(WTF)!<span class='textSymbol' style='color: Chocolate;'>\&#128169;</span>$1!;
		#$$lineR =~
		# s!\:\)!<span class='textSymbol' style='color: lightgreen; background-color: #808080;'>\&#128578;</span>!g
		# 			;    # or \&#9786;
		$$lineR =~ s!\:\)!😊!g;
		# Three or more @'s on a line by themselves produce a "flourish" section break.
		if ($$lineR =~ m!^@@@@*$!)
			{
			my $sectionImage = FlourishLink();
			$$lineR =~ s!@@@@*!$sectionImage!;
			}

		# A (sort of) progress bar.
		# Eg HBAR(90, 100, 200px, 12px, green) for a bar that's
		# set to 90 out of 100, 200px long, 12 px high, and green.
		if ($$lineR =~ m!HBAR\(([^)]+)\)!)
			{
			my $args     = $1;
			my @argArray = split(/, */, $args);
			my $numArgs  = @argArray;
			if ($numArgs == 5)
				{
				my $bar = StaticProgressBar($argArray[0], $argArray[1], $argArray[2], $argArray[3],
					$argArray[4]);
				if ($bar ne '')
					{
					$$lineR =~ s!HBAR\(([^)]+)\)!$bar!;
					}
				}
			}

		# Messes up glossary popups: $$lineR =~ s!FLASH!<span class='smallCaps'>FLASH</span>!g;
		}
}

sub StaticProgressBar {
	my ($value, $max, $width, $height, $accentColor) = @_;
	my $styleStuff = "style='height: $height; width: $width; accent-color: green;'";
	my $bar        = "<progress value='$value' max='$max' $styleStuff></progress>";
	return ($bar);
}

# Bulleted lists start with space? hyphen hyphen* space? then not-a-hyphen, and then anything goes.
# - two levels are supported
#- an unordered list item begins flush left with a '-', '+', or '*'.
# - optionally you can put one or more spaces at the beginning of the line.
#   -- if you put two or more of '-', '+', or '*', eg '--' or '+++', you'll get a second-level entry.
# To make it prettier in the original text, you can insert spaces at the beginning of the line.
#   A top-level or second-level item can continue in following paragraphs.
# To have the following paragraphs count as part of an item, begin each with one or more tabs or spaces.
# The leading spaces or tabs will be suppressed in the HTML display.
#     ---++** Another second-level item, with excessive spaces.
sub UnorderedList {
	my ($lineR, $unorderedListDepthR, $indentClass, $doingPOD) = @_;

	if ($$lineR =~ m!^\s*([-+*][-+*]*)\s+([^-].+)$!)
		{
		my $listSignal = $1;
		# One 'hyphen' is first level, two 'hyphens' is second level.
		if (length($listSignal) == 1)
			{
			$$unorderedListDepthR = 1;
			my $classAttr = ClassAttribute('outdent-unordered', $indentClass);
			$$lineR = "<p$classAttr>" . '&nbsp;&bull; ' . $2 . '</p>';  # &#9830;(diamond) or &bull;
			 #$$lineR = '<p class="outdent-unordered">' . '&nbsp;&bull; ' . $2 . '</p>'; # &#9830;(diamond) or &bull;
			}
		else
			{
			$$unorderedListDepthR = 2;
			my $classAttr = ClassAttribute('outdent-unordered-sub', $indentClass);
			$$lineR =
				  "<p$classAttr>"
				. '&#9702; '
				. $2
				. '</p>';    # &#9702; circle, &#9830;(diamond) or &bull;
			 #$$lineR = '<p class="outdent-unordered-sub">' . '&#9702; ' . $2 . '</p>'; # &#9702; circle, &#9830;(diamond) or &bull;
			}
		}
	elsif ($$unorderedListDepthR > 0 && $$lineR =~ m!^\s+!)
		{
		if ($doingPOD)
			{
			$$lineR =~ s!^ !!;    # That's a space
			}
		else
			{
			$$lineR =~ s!^ +!!;    # That's a space(s)
			}
		if ($$unorderedListDepthR == 1)
			{
			my $classAttr = ClassAttribute('outdent-unordered-continued', $indentClass);
			$$lineR = "<p$classAttr>" . $$lineR . '</p>';
			#			$$lineR = '<p class="outdent-unordered-continued">' . $$lineR . '</p>';
			}
		else
			{
			my $classAttr = ClassAttribute('outdent-unordered-sub-continued', $indentClass);
			$$lineR = "<p$classAttr>" . $$lineR . '</p>';
			#			$$lineR = "<p class="outdent-unordered-sub-continued">" . $$lineR . '</p>';
			}
		}
	else
		{
		$$unorderedListDepthR = 0;
		}
}

# Ordered lists: eg 4. or 4.2 preceded by optional whitespace and followed by at least one space.
# Ordered lists are auto-numbered, provided the following guidelines are followed:
# 1. Two levels, major (2.) and minor (2.4) are supported
# 2. If the first entry in a list starts with a number, that number is used as the
#    starting number for the list.
# 3. '#' can be used as a placeholder, but it's not recommended because if you want to refer
#    to a numbered entry you have to know the number ("see #.# above" can't be filled in for you
#    without AI-level intelligence). In practice, careful numbering by hand is more useful.
# 4. If you use two levels, there should be a single level entry starting off each top-level
#    item, such as the "1." "2." "3." entries in 1., 1.1, 1.2, 2., 2.1, 3., 3.1.
# An item can have more than one paragraph. To signal that a paragraph belongs to a list item,
# begin the paragraph with one or more spaces or tabs. The leading spaces or tabs will be
# suppressed in the resulting HTML.
# Naming: "ol-1-2-c" = ordered list - one digit top level - two digits second - continuation
#  paragraph.
# "ol-2" = ordered list - two digits top level, no second level, first paragraph.
#
# Ordered lists from Pod files start with
# 'XOLNX. ' or 'XOLNX.XOLNX ' for main or sub items, and numbering starts at 1.
sub OrderedList {
	my ($lineR, $listNumberR, $subListNumberR, $indentClass) = @_;

	# A major list item, eg "3.":
	if ($$lineR =~ m!^\s*(\d+|\#)\. +(.+?)$! || $$lineR =~ m!^\s*(XOLNX)\. +(.+?)$!)
		{
		my $suggestedNum = $1;
		my $trailer      = $2;
		if ($suggestedNum eq '#' || $suggestedNum eq 'XOLNX')
			{
			$suggestedNum = 0;
			}
		if ($$listNumberR == 0 && $suggestedNum > 0)
			{
			$$listNumberR = $suggestedNum;
			}
		else
			{
			++$$listNumberR;
			}

		$$subListNumberR = 0;
		my $class     = (length($suggestedNum) > 1) ? "ol-2" : "ol-1";
		my $classAttr = ClassAttribute($class, $indentClass);
		$$lineR = "<p$classAttr>" . "$$listNumberR. $trailer" . '</p>';
		}
	# A minor entry, eg "3.1":
	elsif ($$lineR =~ m!^\s*(\d+|\#)\.(\d+|\#) +(.+?)$!
		|| $$lineR =~ m!^\s*(XOLNX)\.(XOLNX) +(.+?)$!)
		{
		my $suggestedNum       = $1;    # not used
		my $secondSuggestedNum = $2;    # not used
		my $trailer            = $3;

		++$$subListNumberR;
		if ($$listNumberR <= 0)
			{
			$$listNumberR = 1;
			}
		if (length($$listNumberR) > 1)
			{
			my $class     = (length($$subListNumberR) > 1) ? "ol-2-2" : "ol-2-1";
			my $classAttr = ClassAttribute($class, $indentClass);
			$$lineR = "<p$classAttr>" . "$$listNumberR.$$subListNumberR $trailer" . '</p>';
			}
		else
			{
			my $class     = (length($$subListNumberR) > 1) ? "ol-1-2" : "ol-1-1";
			my $classAttr = ClassAttribute($class, $indentClass);
			$$lineR = "<p$classAttr>" . "$$listNumberR.$$subListNumberR $trailer" . '</p>';
			}
		}
	# Line continues an item if we're in one and it starts with one or more tabs or spaces.
	elsif ($$listNumberR > 0 && $$lineR =~ m!^\s+!)
		{
		$$lineR =~ s!^\s+!!;
		if ($$subListNumberR > 0)
			{
			if (length($$listNumberR) > 1)
				{
				my $class     = (length($$subListNumberR) > 1) ? "ol-2-2-c" : "ol-2-1-c";
				my $classAttr = ClassAttribute($class, $indentClass);
				$$lineR = "<p$classAttr>" . $$lineR . '</p>';
				}
			else
				{
				my $class     = (length($$subListNumberR) > 1) ? "ol-1-2-c" : "ol-1-1-c";
				my $classAttr = ClassAttribute($class, $indentClass);
				$$lineR = "<p$classAttr>" . $$lineR . '</p>';
				}
			}
		else
			{
			my $class     = (length($$listNumberR) > 1) ? "ol-2-c" : "ol-1-c";
			my $classAttr = ClassAttribute($class, $indentClass);
			$$lineR = "<p$classAttr>" . $$lineR . '</p>';
			}
		}
	else
		{
		# A blank line or line that doesn't start with a space or tab restarts the auto numbering. Revision, no restart for an immediate unordered list item.
		if ($$lineR =~ m!^\s*$! || $$lineR !~ m!^\s! || $$lineR !~ m!^\s*([-+*][-+*]*)\s+([^-].+)$!)
			{
			$$listNumberR    = 0;
			$$subListNumberR = 0;
			}
		}
}

sub HorizontalRule {
	my ($lineR, $lineNum, $indentClass) = @_;

	# <hr> equivalent for three or four === or --- or ~~~
	# If it's === or ====, use a slightly thicker rule.
	my $imageName = ($$lineR =~ m!^\=\=\=\=?!)        ? 'mediumrule4.png' : 'slimrule4.png';
	my $height    = ($imageName eq 'mediumrule4.png') ? 6                 : 3;
	my $rowID     = 'R' . $lineNum;
	my $classAttr = ClassAttribute('vam', $indentClass);
	$$lineR =
"<tr id='$rowID'><td n='$lineNum'></td><td$classAttr><img style='display: block;' src='$imageName' width='98%' height='$height' /></td></tr>";
}

# Convert a <pre> marker line to an image.
sub PreRule {
	my ($lineR, $lineNum, $indentClass) = @_;
	my $imageName = 'slimrule4.png';                         # 'slimrule4.png'; 'mediumrule4.png'
	my $height    = 3;                                       # 3; 6;
	my $spacer    = (index($$lineR, ' ') == 0) ? ' ' : '';
	my $pClass =
		($spacer eq '') ? "class='ruleHeightPara'" : " class='outdent-unordered ruleHeightPara'";
	my $classAttr = " class='vam'";
	my $rowID     = 'R' . $lineNum;

	$$lineR =
"<tr id='$rowID'><td n='$lineNum'></td><td$classAttr><img style='display: block;' src='$imageName' width='98%' height='$height' /></td></tr>";
}

# Heading(\$lines[$i], \$lines[$i-1], $underline, \@jumpList, $i);
# Note if doing underlined header then line before will have td etc, but
# if doing # header then the line we're on will be plain text.
# Note line counts as # header only if the #'s are followed by at least one space.
# Added Feb 2024, require blank line before # header, except at doc start (see above).
sub Heading {
	my ($lineR, $lineBeforeR, $underline, $jumpListA, $i) = @_;

	# Use text of header for anchor id if possible.
	my $isHashedHeader = 0;    #  ### header vs underlined header
	my $beforeHeader   = '';
	my $headerProper   = '';
	my $afterHeader    = '';
	my $headerLevel    = 0;
	# ### style heading, heading is on $lineR.
	if ($$lineR =~ m!^ {0,3}(#.+)$!)
		{
		$isHashedHeader = 1;
		$beforeHeader   = '';
		my $rawHeader = $1;
		$afterHeader = '';
		$rawHeader =~ m!^(#+)!;
		my $hashes = $1;
		$headerLevel = length($hashes);
		if ($i <= 1)    # right at the top of the document, assume it's a document title <h1>
			{
			$headerLevel = 1;
			}
		$rawHeader =~ s!^#+\s+!!;
		$rawHeader =~ s!\s*\#+$!!;
		$headerProper = $rawHeader;
		}
	# Underlined heading, heading is on $lineBeforeR.
	elsif ($$lineBeforeR =~ m!^(<tr id='R\d+'><td[^>]+></td><td>)(.*?)(</td></tr>)$!)
		{
		$beforeHeader = $1;
		$headerProper = $2;
		$afterHeader  = $3;
		if (substr($underline, 0, 1) eq '=')
			{
			$headerLevel = 2;
			}
		elsif (substr($underline, 0, 1) eq '-')
			{
			$headerLevel = 3;
			}
		elsif (substr($underline, 0, 1) eq '~')
			{
			$headerLevel = 4;
			}
		if ($i == 1)    # right at the top of the document, assume it's a document title <h1>
			{
			$headerLevel = 1;
			}
		}

	# Mark up as an ordinary line and return if no header pattern matched.
	if (!defined($headerProper) || $headerProper eq '')
		{
		++$i;           # Convert to 1-based line number.
		my $rowID = 'R' . $i;
		$$lineR = "<tr id='$rowID'><td n='$i'></td><td>" . $$lineR . '</td></tr>';
		return;
		}

	my ($jumperHeader, $id) = GetJumperHeaderAndId($headerProper, $jumpListA);

	my $contentsClass = 'h' . $headerLevel;

	# For ### hash headers we link to $i+1, for underlined link to $i.
	# im-text-ln is short for IntraMine text line.
	# Note $i is 0-based, but im-text-ln is 1-based, so $i refers to line $i-1.
	if ($isHashedHeader)
		{
		++$i;    # $i is now a 1-based line number.
		my $rowID = 'R' . $i;
		$$lineR =
			  "<tr id='$rowID'><td n='$i'></td><td>"
			. "<$contentsClass id=\"$id\">$headerProper</$contentsClass>"
			. '</td></tr>';
		}
	else
		{
		# Turn the underline into a tiny blank row, make line before look like a header
		$$lineR = "<tr class='shrunkrow'><td></td><td></td></tr>";
		$$lineBeforeR =
			"$beforeHeader<$contentsClass id=\"$id\">$headerProper</$contentsClass>$afterHeader";
		# Back out any "outdent" wrapper that might have been added, for better alignment.
		if ($jumperHeader =~ m!^<p!)
			{
			$jumperHeader =~ s!^<p[^>]*>!!;
			$jumperHeader =~ s!</p>$!!;
			}
		}

	my $jlStart = "<li class='$contentsClass' im-text-ln='$i'><a href='#$id'>";
	my $jlEnd   = "</a></li>";
	push @$jumpListA, $jlStart . $jumperHeader . $jlEnd;
}

# $jumperHeader is $headerProper (orginal header text) with HTML etc removed.
# $id also has unicode etc removed, and is forced to be unique.
sub GetJumperHeaderAndId {
	my ($headerProper, $jumpListA) = @_;

	my $id = $headerProper;
	# Remove leading white from header, it looks better.
	$headerProper =~ s!^\s+!!;
	$headerProper =~ s!^&nbsp;!!g;
	# A minor nuisance, we have span, strong, em wrapped around some or all of the header,
	# get rid of that in the id.
	# And thanks to links just being added, also remove <a ...> and </a> and <img ...>.
	# Rev, remove from both TOC entry and id.
	$id =~ s!<[^>]+>!!g;
	$id =~ s!^\s+!!;
	$id =~ s!\s+$!!;
	$id =~ s!\t+! !g;
	my $jumperHeader = $id;
	$id = GFMSectionLink($id, 0);

	return ($jumperHeader, $id);
}

{ ##### Section links
my %Seen_slugs;

sub InitSectionLinksSeen {
	%Seen_slugs = ();
}

# Generate a GFM style unique id for heading text in a txt document.
# If $mustExistAlready == 0, we are generating the id's.
# If $mustExistAlready == 1, we are checking if arbitrary text is an id,
# return the id if seen or '' otherwise.
sub GFMSectionLink {
	my ($heading_text, $mustExistAlready) = @_;

	# 1. Strip out markdown inline elements first (bold, italics, code blocks)
	my $clean_text = $heading_text;
	$clean_text =~ s/\*\*|__//g;    # Strip bold syntax
	$clean_text =~ s/\*|_//g;       # Strip italic syntax
	$clean_text =~ s/`//g;          # Strip inline backtick code syntax
	$clean_text =~ s/<[^>]*>//g;    # Strip inline HTML tags (like <kbd>)

	# 2. Convert to lowercase
	$clean_text = lc($clean_text);

	# Remove &amp;.
	$clean_text =~ s!\&amp;!!g;

	# 3. Strip all characters that are NOT letters, numbers, spaces, hyphens, or underscores
	# [^\p{L}\p{M}\p{N}\s\-_] handles alphanumeric global characters safely
	$clean_text =~ s/[^\p{L}\p{M}\p{N}\s\-_]//g;

	# 4. Replace spaces with single hyphens
	$clean_text =~ s/\s+/-/g;

	my $final_slug = $clean_text;
	if (!$mustExistAlready)
		{
		# 5. Handle deduplication if the exact same slug already exists in this document
		if (exists $Seen_slugs{$clean_text})
			{
			$Seen_slugs{$clean_text}++;
			$final_slug = "$clean_text-" . ($Seen_slugs{$clean_text} - 1);
			}
		else
			{
			$Seen_slugs{$clean_text} = 1;
			}
		}
	else
		{
		if (!(exists $Seen_slugs{$clean_text}))
			{
			$final_slug = '';
			}
		}

	# Return the rendered section link.
	return ($final_slug);
}
}    ##### Section links

# Turn anchor eg
# _ALB_C<code> -- code text    _ARB__ALP_id=C%3Ccode%3E_--_code_text_ARP_
# into a real anchor <a id='C%3Ccode%3E_--_code_text'>C<code> -- code text    </a>
# Anchor requires all four of XALBX XARBX XALPX XARPX
# and also the 'id=' just after XALPX.
# This is mainly for POD files, but you can your own to a .txt
# file, eg _ALB_Text for anchor_ARB__ALP_id=uniqueid_ARP_
#  - just be aware there is no checking that the id
# is unique.
sub Anchor {
	my ($lineR) = @_;

	my $anchorStartPosition = 0;
	while (($anchorStartPosition = index($$lineR, 'XALBX')) >= 0)
		{
		my $leftIdx = $anchorStartPosition;
		# Extract text.
		my $startRepPosition = $leftIdx;
		$leftIdx += length('XALBX');
		my $rightIdx = index($$lineR, 'XARBX');
		if ($rightIdx < 0)
			{
			return;
			}
		my $displayedText = substr($$lineR, $leftIdx, $rightIdx - $leftIdx);

		# Extract id.
		$leftIdx = index($$lineR, 'XALPX');
		if ($leftIdx < 0)
			{
			return;
			}
		$leftIdx += length('XALPX');
		my $idIndex = index($$lineR, 'id=', $leftIdx);
		if ($idIndex != $leftIdx)    # No 'id=', no link. Abort the whole process here.
			{
			return;
			}
		$leftIdx += 3;               # Skip 'id='
		$rightIdx = index($$lineR, 'XARPX');
		if ($rightIdx < 0)
			{
			return;
			}
		my $endRepPosition = $rightIdx + length('XARPX');
		my $id             = substr($$lineR, $leftIdx, $rightIdx - $leftIdx);

		my $anchor = "<a id='$id'>$displayedText</a>";

		$$lineR =
			substr($$lineR, 0, $startRepPosition) . $anchor . substr($$lineR, $endRepPosition);
		}
}

# Where a line begins with TABLE, convert lines following TABLE that contain tab(s) into an
# HTML table. We have already put in line numbers and <tr> with <td> for the line numbers and
# contents proper, see just above.
# A table begins with TABLE followed by optional text, provided the first character in the optional
# text is one of space tab underscore colon period hyphen. The following line must also
# contain at least one tab. The table continues for all following lines containing at least one tab.
## Cells are separated by one or more tabs. Anything else, even a space, counts as cell content. ##
# The opening TABLE is suppressed. Text after TABLE is used as the caption.
# If TABLE is the only text on the line, the line is made shorter in height.
# Now, the whole body of a document is in a single table with
# each row having cells for line number and actual content. For a TABLE, the
# body table is ended with </table>, our special TABLE is put in, and then a regular
# body table is started up again with <table> afterwards. The overall <table> and </table>
# wrappers for the body are done at the end of GetPrettyTextContents().
# For the TABLE line: end previous (body) table, start new table, remove TABLE from line and also
# line number if there is no text following TABLE, and give the row class='shrunkrow'
# (in the table being ended).
# But if TABLE is followed by text on the same line, display the line, including the line number.
# Any following text becomes the table caption (TABLE is always removed from the text).
# Subsequent lines: first table row is <th> except for the line number which is <td>. Every table
# row starts with a line number, so there is one extra column in each row for that.
# At table end, tack on </table><table> to revert back to the regular document body table.
# In content rows, if there are too many cells then the rightmost will be combined into one
# And if there are too few, colspan will extend the last cell.
# To "skip" a column, put an unobtrusive character such as space or period for its content
# (it will be centered up).
# Any character that's not a tab counts as content for a cell.
# If a cell starts with <\d+> it's treated as a colspan request. The last cell doesn't need a
# <N> to span the remaining columns.
# If a cell starts with <L> or <R> or <C>, text in the cell is aligned left or right or center.
# Colspan and alignment can be combined, eg <C3>.
# See Gloss.txt for examples.
sub PutTablesInText {
	my ($lines_A) = @_;
	my $numLines = @$lines_A;
	my %alignmentString;
	$alignmentString{'L'} = " class='left_cell'";
	$alignmentString{'R'} = " class='right_cell'";
	$alignmentString{'C'} = " class='centered_cell'";

	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		if (   $lines_A->[$i] =~ m!^<tr id='R\d+'><td[^>]+></td><td>TABLE(</td>|[_ \t:.-])!
			&& $i < $numLines - 1
			&& $lines_A->[$i + 1] =~ m!\t!)
			{
			my $numColumns    = 0;
			my $tableStartIdx = $i;
			my $idx           = $i + 1;
			my $startIdx      = $idx;

			# Preliminary pass, determine the maximum number of columns. Rather than check all the
			# rows, assume a full set of columns will be found on the first or second row, and
			# no colspans. Ok, four rows. Otherwise madness reigns.
			my @cellMaximumChars;

			GetMaxColumns($idx, $numLines, $lines_A, \$numColumns, \@cellMaximumChars);

			# Start the table, with optional title.
			StartNewTable($lines_A, $tableStartIdx, \@cellMaximumChars, $numColumns);

			# Main pass, make the table rows.
			$idx = $startIdx;
			$idx = DoTableRows($idx, $numLines, $lines_A, $numColumns, \%alignmentString);

			# Stop/start table on the last line matched.
			# No start of new table if we're at the bottom.
			if ($idx == $numLines)
				{
				$lines_A->[$idx - 1] = $lines_A->[$idx - 1] . '</tbody></table>';
				}
			else
				{
				$lines_A->[$idx - 1] =
					$lines_A->[$idx - 1] . '</tbody></table><table class=\'imt\'><tbody>';
				}
			}    # if TABLE
		}    # for (my $i = 0; $i <$numLines; ++$i)
}

# Check first few rows, determine maximum number of columns and length of each cell.
sub GetMaxColumns {
	my ($idx, $numLines, $lines_A, $numColumnsR, $cellMaximumChars_A) = @_;

	my $rowsChecked = 0;
	while ($idx < $numLines && $lines_A->[$idx] =~ m!\t! && ++$rowsChecked <= 4)
		{
		$lines_A->[$idx] =~ m!^<tr id='R\d+'><td[^>]+></td><td>(.+?)</td></tr>!;
		my $content           = $1;
		my @contentFields     = split(/\t+/, $content);
		my $currentNumColumns = @contentFields;
		if ($$numColumnsR < $currentNumColumns)
			{
			$$numColumnsR = $currentNumColumns;
			}
		for (my $j = 0 ; $j < $currentNumColumns ; ++$j)
			{
			if (  !defined($cellMaximumChars_A->[$j])
				|| length($cellMaximumChars_A->[$j]) < length($contentFields[$j]))
				{
				$cellMaximumChars_A->[$j] = length($contentFields[$j]);
				}
			}

		++$idx;
		}
}

sub StartNewTable {
	my ($lines_A, $tableStartIdx, $cellMaximumChars_A, $numColumns) = @_;

	if ($lines_A->[$tableStartIdx] =~ m!TABLE[_ \t:.-]+\S!)
		{
		# Use supplied text after TABLE as table "caption".
		if ($lines_A->[$tableStartIdx] =~
			m!^(<tr id='R\d+'><td[^>]+></td><td>)TABLE[_ \t:.-]+(.+?)(</td></tr>)!)
			{
			# Arg, caption can be no wider than the table, disregarding the caption. ?!?!?
			# So we'll just use text above the table if the caption is too long.
			#$lines_A->[$i] = "$1$3</table><table class='bordered'><caption>$2</caption>";
			my $pre     = $1;
			my $caption = $2;
			my $post    = $3;

			# If the caption will be roughly no wider than the resulting table,
			# use a caption. But if the caption will be smaller than the table,
			# just use slightly indented text. An empty line has
			# about 36 characters, the rest is the caption. Less 6 for "TABLE ".
			# A table row will be as wide as needed for the widest cell in each column,
			# and count the width of one character between columns.
			my $captionChars     = length($caption);
			my $longestLineChars = 0;
			for (my $j = 0 ; $j < @$cellMaximumChars_A ; ++$j)
				{
				$longestLineChars += $cellMaximumChars_A->[$j];
				}
			$longestLineChars += $numColumns - 1;
			if ($captionChars < $longestLineChars)
				{
				$lines_A->[$tableStartIdx] =
"$pre$post</tbody></table><table class='bordered imt'><caption>$caption</caption><thead>";
				}
			else
				{
				$lines_A->[$tableStartIdx] =
"$pre&nbsp; &nbsp;&nbsp; &nbsp;&nbsp;<span class='fakeCaption'>$caption</span>$post</tbody></table><table class='bordered imt'><thead>";
				}
			}
		else
			{
			# Probably a maintenance failure. Struggle on.
			$lines_A->[$tableStartIdx] =
"<tr class='shrunkrow'><td></td><td></td></tr></tbody></table><table class='bordered imt'><thead>";
			}
		}
	else    # no caption
		{
		$lines_A->[$tableStartIdx] =
"<tr class='shrunkrow'><td></td><td></td></tr></tbody></table><table class='bordered imt'><thead>";
		}
}

sub DoTableRows {
	my ($idx, $numLines, $lines_A, $numColumns, $alignmentString_H) = @_;

	my $isFirstTableContentLine = 2;    # Allow up to two headers rows up top.
	while ($idx < $numLines && $lines_A->[$idx] =~ m!\t!)
		{
		# Grab line number and content.
		$lines_A->[$idx] =~ m!^<tr id='R\d+'><td\s+n\=['"](\d+)['"]></td><td>(.+?)</td></tr>!;
		my $lineNum           = $1;
		my $content           = defined($2) ? $2 : '';
		my $gutterMarkerStuff = '';
		if (!defined($2))
			{
			$lines_A->[$idx] =~ m!^<tr id='R\d+'><td\s+n\=['"](\d+)(.+?)</td><td>(.+?)</td></tr>!;
			$lineNum           = $1;
			$gutterMarkerStuff = $2;
			$content           = $3;
			}

		# Break content into cells. Separator is one or more tabs.
		my @contentFields     = split(/\t+/, $content);
		my $currentNumColumns = @contentFields;

		# Determine the colspan of each field. If the field starts with <[LRC]?N> where N
		# is an integer, use that as the colspan. If we're at the last field
		# and don't have enough columns yet, add them to the last field.
		my $numColumnsIncludingSpans = 0;
		my @colSpanForFields;
		my @alignmentForFields;
		my $lastUsableFieldIndex = -1;

		for (my $j = 0 ; $j < $currentNumColumns ; ++$j)
			{
			my $requestedColSpan = 0;
			my $alignment        = '';
			# Look for <[LRC]\d+> at start of cell text. Eg <R>, <C3>, <4>.
			if ($contentFields[$j] =~
				m!^(\&#60;|\&lt\;|\<)([LRClrc]?\d+|[LRClrc])(\&#62;|\&gt\;|\>)!)
				{
				my $alignSpan = $2;
				if ($alignSpan =~ m!(\d+)!)
					{
					$requestedColSpan = $1;
					if ($requestedColSpan <= 1)
						{
						$requestedColSpan = 0;
						}
					}
				if ($alignSpan =~ m!([LRClrc])!)
					{
					$alignment = uc($1);
					}
				}
			push @colSpanForFields,   $requestedColSpan;
			push @alignmentForFields, $alignment;
			$numColumnsIncludingSpans += ($requestedColSpan > 0) ? $requestedColSpan : 1;

			# Ignore <N> if max columns has been hit. Note when it happens.
			if ($numColumnsIncludingSpans >= $numColumns)
				{
				$lastUsableFieldIndex = $j unless ($lastUsableFieldIndex >= 0);
				$colSpanForFields[$j] = 0;
				}

			if ($j == $currentNumColumns - 1)    # last entry
				{
				if ($lastUsableFieldIndex < 0)
					{
					$lastUsableFieldIndex = $currentNumColumns - 1;
					}

				if ($numColumnsIncludingSpans < $numColumns)
					{
					$colSpanForFields[$j] = $numColumns - $numColumnsIncludingSpans + 1;
					}
				# Note $numColumnsIncludingSpans > $numColumns shouldn't happen
				}

			# Remove the colspan hint <N> from field.
			$contentFields[$j] =~ s!^(\&#60;|\&lt\;|\<)([LRClrc]?\d+|[LRClrc])(\&#62;|\&gt\;|\>)!!;
			}

		my $cellName = ($isFirstTableContentLine) ? 'th' : 'td';
		my $newLine;

		# A line with nothing but spaces for content will be shrunk vertically.
		if ($content =~ m!^\s+$!)
			{
			$newLine = "<tr class='reallyshrunkrow'><td></td>";
			$newLine .= "<td></td>" x $numColumns;
			$newLine .= "</tr>";
			}
		else
			{
			# Leftmost cell is for line number.
			my $rowID = 'R' . $lineNum;
			if (defined($gutterMarkerStuff) && $gutterMarkerStuff ne '')
				{
				$newLine = "<tr id='$rowID'><$cellName n='$lineNum$gutterMarkerStuff</$cellName>";
				}
			else
				{
				$newLine = "<tr id='$rowID'><$cellName n='$lineNum'></$cellName>";
				}
			for (my $j = 0 ; $j <= $lastUsableFieldIndex ; ++$j)
				{
				# A single non-word char such as a space or period is taken as a signal for
				# an empty cell. Just centre it up, which makes it less obtrusive.
				if ($contentFields[$j] =~ m!^\W$!)
					{
					$newLine = $newLine
						. "<$cellName class='centered_cell'>$contentFields[$j]</$cellName>";
					}
				else
					{
					# Leading spaces are typically for numeric alignment and should be preserved.
					# We'll adjust for up to six spaces at the start of cell contents, replacing
					# every second space with a non-breaking space, starting with the first space.
					if (index($contentFields[$j], ' ') == 0)
						{
						$contentFields[$j] =~ s!^     !&nbsp; &nbsp; &nbsp;!;    # five spaces there
						$contentFields[$j] =~ s!^   !&nbsp; &nbsp;!;             # three spaces
						$contentFields[$j] =~ s!^ !&nbsp;!;                      # one space
						}

					my $colspanStr = '';
					if (defined($colSpanForFields[$j]) && $colSpanForFields[$j] > 1)
						{
						$colspanStr = " colspan='$colSpanForFields[$j]'";
						}

					my $alignStr = '';
					if (defined($alignmentForFields[$j]) && $alignmentForFields[$j] ne '')
						{
						$alignStr = $alignmentString_H->{$alignmentForFields[$j]};
						}

					# Center up multi-column text by default.
					if ($colspanStr ne '' && $alignmentForFields[$j] eq '')
						{
						$alignStr = $alignmentString_H->{'C'};
						}

					$newLine =
						$newLine . "<$cellName$colspanStr$alignStr>$contentFields[$j]</$cellName>";
					}
				}
			}
		$newLine = $newLine . '</tr>';

		$lines_A->[$idx] = $newLine;

		# To allow for grouping headers above the headers proper, don't cancel
		# $isFirstTableContentLine until a full set of column entries is seen, or we've
		# seen two rows (there have to be limits).
		if ($isFirstTableContentLine > 0)
			{
			--$isFirstTableContentLine;

			if ($currentNumColumns == $numColumns && $isFirstTableContentLine > 0)
				{
				$isFirstTableContentLine = 0;
				}

			# Terminate thead and start tbody at end of header row(s).
			if ($isFirstTableContentLine == 0)
				{
				$lines_A->[$idx] .= '</thead><tbody>';
				}
			}

		++$idx;
		}

	return ($idx);
}

# Loop over the whole document, put in "toothpick" tables.
sub PutToothpickTablesInText {
	my ($lines_A) = @_;
	my $numLines = @$lines_A;
	my %alignmentString;
	$alignmentString{'L'} = " class='left_cell'";
	$alignmentString{'R'} = " class='right_cell'";
	$alignmentString{'C'} = " class='centered_cell'";

	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		# With $i indexing the header line, look for a following line of pure |-: characters
		# (alignment line). There might be a second header line just above $i.
		# Num columns in header and alignment must agree or no table.
		if (   $i < $numLines - 1
			&& $lines_A->[$i + 1] =~
			m!^<tr id='R\d+'><td\s+n\=['"](\d+)[^>]+></td><td>([+= |:\-]+)</td></tr>!
			&& index($lines_A->[$i + 1], '|') >= 0
			&& index($lines_A->[$i],     '|') >= 0)
			{
			my $numColumns   = 0;
			my $idx          = $i;
			my $startIdx     = $idx;
			my $dataStartIdx = $idx + 2;

			# Preliminary pass, determine the maximum number of columns. For toothpick
			# tables, the (immediate) header and the alignment line must agree.
			my @colAlignment;    # 'L', 'C', 'R' for Left, Center, Right
			GetNumToothpickColsAndAlignment($startIdx, $numLines, $lines_A, \$numColumns,
				\@colAlignment);
			if ($numColumns < 1)
				{
				++$i;
				next;
				}

			# Do the first header row.
			PutToothpickTableRow($lines_A, $startIdx, 'th', $numColumns, \%alignmentString,
				\@colAlignment);
			# There could be a second header row above the first one.
			if ($i > 0 && index($lines_A->[$i - 1], '|') >= 0)
				{
				#--$idx;
				--$startIdx;
				PutToothpickTableRow($lines_A, $startIdx, 'th', $numColumns, \%alignmentString,
					\@colAlignment);
				}

			# Shrink the algnment row and close header, start data.
			$lines_A->[$idx + 1] = "</head><tbody><tr class='reallyshrunkrow'><td></td>";
			$lines_A->[$idx + 1] .= "<td></td>" x $numColumns;
			$lines_A->[$idx + 1] .= "</tr>";
			# Start the table, with optional title.
			StartNewToothpickTable($lines_A, $startIdx);

			# Do the data rows
			my $dataIdx = $dataStartIdx;
			while (
				$dataIdx < $numLines
				&& (index($lines_A->[$dataIdx], '|') >= 0
					|| JustOneBlankLine($lines_A, $dataIdx, $numLines))
				)
				{
				PutToothpickTableRow($lines_A, $dataIdx, 'td', $numColumns, \%alignmentString,
					\@colAlignment);
				++$dataIdx;
				}

			# Try to pick up a MultiMarkdown table caption.
			if ($dataIdx < $numLines && $lines_A->[$dataIdx] =~ m!(\[.+?\])!)
				{
				my $caption = $1;
				$lines_A->[$dataIdx] = "<tr class='reallyshrunkrow'><td></td></tr>";
				InsertToothpickCaption($lines_A, $startIdx, $caption);
				}

			EndToothpickTable($lines_A, $dataIdx, $numLines);

			$i = $dataIdx;
			}
		}

}

# $tableStartIdx is the index of the first header row (there might be a following one).
# Here we're just getting the new table started on the first header row.
sub StartNewToothpickTable {
	my ($lines_A, $tableStartIdx) = @_;

	$lines_A->[$tableStartIdx] =
		"</tbody></table><table class='bordered imt'><thead>" . $lines_A->[$tableStartIdx];
}

sub InsertToothpickCaption {
	my ($lines_A, $startIdx, $caption) = @_;
	$caption =~ s!^\[!!;
	$caption =~ s!\]$!!;
	$lines_A->[$startIdx] =~
s!<table class='bordered imt'><thead>!<table class='bordered imt'><caption>$caption</caption><thead>!;
}

sub EndToothpickTable {
	my ($lines_A, $idx, $numLines) = @_;
	# Stop/start table on the last line matched.
	# No start of new table if we're at the bottom.
	if ($idx == $numLines)
		{
		$lines_A->[$idx - 1] = $lines_A->[$idx - 1] . '</tbody></table>';
		}
	else
		{
		$lines_A->[$idx - 1] =
			$lines_A->[$idx - 1] . '</tbody></table><table class=\'imt\'><tbody>';
		}
}

sub JustOneBlankLine {
	my ($lines_A, $dataIdx, $numLines) = @_;
	my $result             = 0;
	my $currentLineIsBlank = 0;
	if ($lines_A->[$dataIdx] =~ m!^<tr id='R\d+'><td\s+n\=['"](\d+)[^>]+></td><td>(.*?)</td></tr>!)
		{
		my $content = $2;
		if ($content eq '')
			{
			$currentLineIsBlank = 1;
			}
		}

	if (!$currentLineIsBlank)
		{
		if (   $lines_A->[$dataIdx] =~ m!<tr\s+class\=['"]shrunkrow['"]>!
			|| $lines_A->[$dataIdx] =~ m!<tr\s+class\=['"]reallyshrunkrow['"]>!
			|| $lines_A->[$dataIdx] eq '')
			{
			$currentLineIsBlank = 1;
			}
		}

	if ($currentLineIsBlank)
		{
		if ($dataIdx < $numLines - 1)
			{
			if ($lines_A->[$dataIdx + 1] =~
				m!^<tr id='R\d+'><td\s+n\=['"](\d+)[^>]+></td><td>(.+?)</td></tr>!)
				{
				# Check that table syntax continues and it's not the start
				# of another table.
				if (index($lines_A->[$dataIdx + 1], '|') >= 0)
					{
					if ($dataIdx == $numLines - 1)
						{
						# End of text, we're done and have a blank
						$result = 1;
						}
					else    # keep looking, might be another table starting
						{
						my $lookAheadIdx       = $dataIdx + 2;
						my $linesChecked       = 1;              # including $dataIdx + 1
						my $foundAlignmentLine = 0;
						while ($lookAheadIdx < $numLines && $linesChecked <= 3)
							{
							if ($lines_A->[$lookAheadIdx] =~
m!^<tr id='R\d+'><td\s+n\=['"](\d+)[^>]+></td><td>([+= |:\-]+)</td></tr>!
								)
								{
								$foundAlignmentLine = 1;
								last;
								}
							++$linesChecked;
							++$lookAheadIdx;
							}
						if (!$foundAlignmentLine)
							{
							$result = 1;
							}
						}
					}
				}
			}
		}

	return ($result);
}

sub PutToothpickTableRow {
	my ($lines_A, $idx, $cellName, $numColumns, $alignmentStringH, $colAlignmentA) = @_;
	# Grab line number and content.
	my $lineNum           = 0;
	my $content           = '';
	my $gutterMarkerStuff = '';    # Can be gutter diff stuff or just a single quote

	if ($lines_A->[$idx] =~ m!^<tr id='R\d+'><td\s+n\=['"](\d+)(.+?)</td><td>(.+?)</td></tr>!)
		{
		$lineNum           = $1;
		$gutterMarkerStuff = $2;
		$content           = $3;
		}
	else
		{
		# Treat as a blank line (stop start tbody too) and return.
		my $newLine = "</tbody><tbody><tr class='reallyshrunkrow'><td></td>";
		$newLine .= "<td></td>" x $numColumns;
		$newLine .= "</tr>";
		$lines_A->[$idx] = $newLine;
		return;
		}

	# Break content into cells and trim spaces. Separator is one pipe '|'.
	# Trim any leading/trailing pipes too.
	my @cells;
	my @cellSpans;
	GetToothpickCells($content, \@cells, \@cellSpans);
	my $rowID              = 'R' . $lineNum;
	my $newLine            = "<tr id='$rowID'><$cellName n='$lineNum$gutterMarkerStuff</$cellName>";
	my $totalColumnsWanted = 0;
	for (my $j = 0 ; $j < @cells ; ++$j)
		{
		$totalColumnsWanted += $cellSpans[$j];
		}
	if ($totalColumnsWanted > $numColumns)
		{
		my $excessColumnCount       = $totalColumnsWanted - $numColumns;
		my $numCells                = @cells;
		my $greatestUsableCellIndex = 0;
		my $lastCellContent         = '';
		my $colCount                = 0;
		for (my $k = 0 ; $k < $numCells ; ++$k)
			{
			$colCount += $cellSpans[$k];
			if ($colCount >= $numColumns)
				{
				$greatestUsableCellIndex = $k;
				if ($colCount > $numColumns)
					{
					$cellSpans[$k] -= $colCount - $numColumns;
					if ($cellSpans[$k] <= 0)
						{
						$cellSpans[$k] = 1;
						}
					}
				last;
				}
			}
		for (my $k = $greatestUsableCellIndex + 1 ; $k < $numCells ; ++$k)
			{
			$cells[$greatestUsableCellIndex] .= " $cells[$k]";
			$cells[$k]     = '';
			$cellSpans[$k] = 0;
			}
		}
	elsif ($totalColumnsWanted < $numColumns)
		{
		my $numCells                = @cells;
		my $greatestUsableCellIndex = $numCells - 1;
		for (my $k = $numCells - 1 ; $k >= 0 ; --$k)
			{
			if ($cellSpans[$k] > 0)
				{
				$greatestUsableCellIndex = $k;
				last;
				}
			}
		if ($greatestUsableCellIndex < 0)
			{
			$greatestUsableCellIndex = 0;
			}
		$cellSpans[$greatestUsableCellIndex] += $numColumns - $totalColumnsWanted;
		}

	for (my $j = 0 ; $j < @cells ; ++$j)
		{
		if ($cellSpans[$j] > 0)
			{
			my $cellAlign = defined($colAlignmentA->[$j]) ? $colAlignmentA->[$j] : 'L';
			my $alignStr =
				defined($alignmentStringH->{$cellAlign})
				? $alignmentStringH->{$cellAlign}
				: $alignmentStringH->{'L'};
			my $colspanStr = '';
			if ($cellSpans[$j] > 1)
				{
				$colspanStr = " colspan='$cellSpans[$j]'";
				}
			my $cellEntry = "<$cellName$colspanStr$alignStr>$cells[$j]</$cellName>";

			$newLine = $newLine . $cellEntry;
			}
		}

	$newLine = $newLine . '</tr>';
	$lines_A->[$idx] = $newLine;
}

# Check $idx (immediate header line) and $idx+1 (alignment line), they must agree.
# "num columns" is one more than internal '|' count.
sub GetNumToothpickColsAndAlignment {
	my ($idx, $numLines, $lines_A, $numColumnsR, $colAlignmentA) = @_;
	my $line  = $lines_A->[$idx];
	my $count = -1;
	if (index($line, '|') >= 0)
		{
		$line =~ m!^<tr id='R\d+'><td\s+n\=['"](\d+)[^>]+></td><td>(.+?)</td></tr>!;
		my $content = $2;
		$content =~ s!^\s*\|\s*!!;
		$content =~ s!\s*\|\s*$!!;
		$count = ($content =~ tr/\|//);
		}

	$line = $lines_A->[$idx + 1];
	my $count2 = -1;
	if (index($line, '|') >= 0)
		{
		$line =~ m!^<tr id='R\d+'><td\s+n\=['"](\d+)[^>]+></td><td>(.+?)</td></tr>!;
		my $content = $2;
		$content =~ s!^\s*\|\s*!!;
		$content =~ s!\s*\|\s*$!!;
		$count2 = ($content =~ tr/\|//);
		# This is the alignment line.
		my @cells = split(/\|/, $content);
		for (my $i = 0 ; $i < @cells ; ++$i)
			{
			# Trim leading and trailing space, and '+'
			$cells[$i] =~ s!^\s+!!;
			$cells[$i] =~ s!\s+$!!;
			$cells[$i] =~ s!\+!!g;
			if (index($cells[$i], ':') == 0)
				{
				if ($cells[$i] =~ m!:$!)
					{
					$colAlignmentA->[$i] = 'C';
					}
				else
					{
					$colAlignmentA->[$i] = 'L';
					}
				}
			elsif ($cells[$i] =~ m!:$!)
				{
				$colAlignmentA->[$i] = 'R';
				}
			else
				{
				$colAlignmentA->[$i] = 'L';
				}
			}
		}

	if ($count >= 0 && $count == $count2)
		{
		# The count of pipe separators is one less than the count of columns.
		++$count;
		$$numColumnsR = $count;
		}
	else
		{
		$$numColumnsR = -1;
		}
}

sub GetToothpickCells {
	my ($content, $cellsA, $cellSpansA) = @_;
	$content =~ s!^\|\s*!!;
	$content =~ s!\s*|$!!;
	@$cellsA = split(/\|/, $content);
	my $numCells              = @$cellsA;
	my $lastOccupiedCellIndex = 0;
	for (my $i = 0 ; $i < $numCells ; ++$i)
		{
		if ($cellsA->[$i] ne '')
			{
			$cellsA->[$i] =~ s!^\s+!!;
			$cellsA->[$i] =~ s!\s+$!!;
			$cellSpansA->[$i] = 1;
			$lastOccupiedCellIndex = $i;
			}
		else
			{
			$cellSpansA->[$i] = 0;
			++$cellSpansA->[$lastOccupiedCellIndex];
			}
		}
}

# Called by GetPrettyPOD().
# Load the file, then convert to HTML using Pod::Simple::HTML.
sub LoadPodFileContents {
	my ($filePath, $loadFromEditor, $octetsR) = @_;
	my $contents = '';

	if ($loadFromEditor)
		{
		my $dummyContents = '';
		if (!LoadFromEditor($filePath, \$dummyContents, \$contents))
			{
			$contents = ReadTextFileDecodedWide($filePath, 1);
			}
		}
	else
		{
		$contents = ReadTextFileDecodedWide($filePath, 1);
		}

	# Stick in =pod if first line is =heading NAME
	if ($contents =~ m!^\=head1 NAME!)
		{
		$contents = "=pod\n\n" . $contents;
		}

	# Some repair is needed before parsing it seems.
	# Comments
	# Specifically, two consecutive headings can mess things up.
	# Headings start with ^=headN where N is a digit.
	my @lines                   = split(/\n/, $contents);
	my $numLines                = @lines;
	my $consecutiveHeadingCount = 0;
	my @fixedLines;

	for (my $i = 1 ; $i < $numLines ; ++$i)
		{
		if (index($lines[$i], "=head") == 0
			&& $lines[$i] =~ m!^\=head\d!)
			{
			++$consecutiveHeadingCount;
			if ($consecutiveHeadingCount == 2)
				{
				--$consecutiveHeadingCount;
				push @fixedLines, '';
				push @fixedLines, $lines[$i];
				}
			else
				{
				push @fixedLines, $lines[$i];
				}
			}
		else
			{
			$consecutiveHeadingCount = 0;
			push @fixedLines, $lines[$i];
			}
		}

	$contents = join("\n", @fixedLines);

	my $p = Pod::Simple::HTML->new;

	$p->no_whining(1);
	$p->parse_characters(1);
	#$p->html_h_level(2);
	my $html;
	$p->output_string(\$html);
	$p->parse_string_document($contents);

	# Strip off the top and bottom, we just want  after "<!-- start doc -->"
	# down to before "<!-- end doc -->"
	my $startDoc = "<!-- start doc -->";
	my $idx      = index($html, "<!-- start doc -->");
	if ($idx > 0)
		{
		my $skipStartLength = length($startDoc);
		$html = substr($html, $idx + $skipStartLength);
		}
	$idx = index($html, "<!-- end doc -->");
	if ($idx > 0)
		{
		$html = substr($html, 0, $idx);
		}

	# Strip any '___top' anchor, not needed.
	my $topAnchor = "<a name='___top' class='dummyTopAnchor' ></a>";
	$idx = index($html, $topAnchor);
	if ($idx >= 0)
		{
		my $skipLength = length($topAnchor);
		$html = substr($html, $idx + $skipLength);
		}

	# And strip comments, easier to do it here than in html2gloss.pm
	$html =~ s!<\!--.*?-->!!gs;

	# TEST ONLY
	# Write out what we have so far.
	#WriteTextFileWide("C:/perlprogs/IntraMine/test/test_pod_4_html.txt", $html);

	$$octetsR = $html;

	return (1);
}

{ ##### Special handling for contents.txt table of CONTENTS files
my $IndexGetsSpecialTreatment;
my $SpecialIndexFileName;
my $ContentTriggerWord;
my $SpecialIndexFont;
my $SpecialIndexFlourishImage;
my $FlourishImageHeight;

sub InitSpecialIndexFileHandling {
	$IndexGetsSpecialTreatment = CVal('INDEX_GETS_SPECIAL_TREATMENT');
	$SpecialIndexFileName      = CVal('SPECIAL_INDEX_NAME');
	$ContentTriggerWord        = CVal('SPECIAL_INDEX_EARLY_TEXT_MUST_CONTAIN');
	$SpecialIndexFont          = CVal('SPECIAL_INDEX_FONT');
	$SpecialIndexFlourishImage = CVal('SPECIAL_INDEX_FLOURISH');
	$FlourishImageHeight       = CVal('SPECIAL_INDEX_FLOURISH_HEIGHT');
}

sub IsSpecialIndexFile {
	my ($filePath, $lines_A) = @_;
	my $result = 0;

	if ($IndexGetsSpecialTreatment)
		{
		if ($filePath =~ m!$SpecialIndexFileName$!i)
			{
			my $numLines = @$lines_A;
			if (   $numLines
				&& $lines_A->[0] =~ m!$ContentTriggerWord!i
				&& $numLines <= 100)
				{
				$result = 1;
				}
			}
		}

	return ($result);
}

sub MakeSpecialIndexFileLookSpecial {
	my ($lines_A) = @_;

	my $numLines = @$lines_A;
	if ($numLines)
		{
		my $flourishImageLink = GetFlourishImageLink();
		$lines_A->[0] =~
s!(<td>)(.*?$ContentTriggerWord.*?)(</td>)!<th align='center'><span id='toc-line'>$2</span><br/>$flourishImageLink</th>!i;
		}
}

sub GetFlourishImageLink {
	my $result = '';
	if (FileOrDirExistsWide($IMAGES_DIR . $SpecialIndexFlourishImage) == 1)
		{
		my $imagePath = $IMAGES_DIR . $SpecialIndexFlourishImage;
		$result = "<img id='flourish-image' src='$SpecialIndexFlourishImage' width='100%'>";
		}

	return ($result);
}
}    ##### Special handling for contents.txt table of CONTENTS files

# Get array contents for "let highlightItems = [XHIGHLIGHTITEMSX];" in FullFile().
# Mark only the first few hits. For now, 50.
sub GetCodeMirrorSearchHitPositions {
	my ($formH, $hitsA, $hitArrayContentsR) = @_;
	my $filePath = $formH->{'FULLPATH'};
	$$hitArrayContentsR = "";

	my $maximumHitsToMark = 50;

	my $octets;
	my $dummyContents;
	if (!LoadTextFileContents($filePath, \$dummyContents, \$octets))
		{
		return;
		}

	my @hits = @$hitsA;
	my @hitLengths;
	for (my $i = 0 ; $i < @hits ; ++$i)
		{
		push @hitLengths, length($hits[$i]);
		}
	my $numHitItems = @hits;
	my @lines       = split(/\n/, $octets);
	my $currPos     = -1;
	my @hitArray;    # array of "[line, charStart, charEnd]"

	my $numHitsSoFar = 0;
	for (my $i = 0 ; $i < @lines ; ++$i)
		{
		$lines[$i] = lc($lines[$i]);
		for (my $j = 0 ; $j < $numHitItems ; ++$j)
			{
			$currPos = 0;
			while (($currPos = index($lines[$i], $hits[$j], $currPos)) >= 0)
				{
				my $endPos = $currPos + $hitLengths[$j];
				push @hitArray, "[$i, $currPos, $endPos]";
				$currPos = $endPos;
				++$numHitsSoFar;
				}
			}
		last if ($numHitsSoFar >= $maximumHitsToMark);
		}

	$$hitArrayContentsR = join(',', @hitArray);
}

{ ##### Theme dark vs light
my %ThemeIsDark;    # $ThemeIsDark{'theme'} = 1 if bkg is dark, 0 if light.
my $flourishLink;

sub SetFlourishLinkBasedOnTheme {
	my ($theme) = @_;
	#my $imageDir = $IMAGES_DIR;
	my $specialIndexFlourishImage = CVal('SPECIAL_INDEX_FLOURISH');

	my $flourishImageName;
	if (ThemeHasDarkBackground($theme))
		{
		#$flourishImageName = 'flourish2_white.png';
		# Take the base name and tack on '_white'.
		$flourishImageName = $specialIndexFlourishImage;
		if ($flourishImageName =~ m!^(.+?)\.(\w+)$!)
			{
			my $baseName  = $1;
			my $extension = $2;
			$flourishImageName = $baseName . '_white.' . $extension;
			}
		}
	else
		{
		$flourishImageName = $specialIndexFlourishImage;
		if ($flourishImageName =~ m!^(.+?)\.(\w+)$!)
			{
			my $baseName  = $1;
			my $extension = $2;
			$flourishImageName = $baseName . '_black.' . $extension;
			}
		}

	$flourishLink = "<img src='$flourishImageName' width='100%'";
}

# Call SetFlourishLinkBasedOnTheme() before calling this.
sub FlourishLink {
	if (!defined($flourishLink) || $flourishLink eq '')
		{
		SetFlourishLinkBasedOnTheme('default');
		}
	return ($flourishLink);
}


sub ThemeHasDarkBackground {
	my ($theme) = @_;
	my $result = defined($ThemeIsDark{$theme}) ? $ThemeIsDark{$theme} : 0;
	return ($result);
}

sub InitThemeIsDark {
	$ThemeIsDark{'3024-day'}                = 0;
	$ThemeIsDark{'3024-night'}              = 1;
	$ThemeIsDark{'abbott'}                  = 1;
	$ThemeIsDark{'abcdef'}                  = 1;
	$ThemeIsDark{'ambiance'}                = 0;
	$ThemeIsDark{'ayu-dark'}                = 1;
	$ThemeIsDark{'ayu-mirage'}              = 1;
	$ThemeIsDark{'base16-dark'}             = 1;
	$ThemeIsDark{'base16-light'}            = 0;
	$ThemeIsDark{'bespin'}                  = 1;
	$ThemeIsDark{'blackboard'}              = 1;
	$ThemeIsDark{'cobalt'}                  = 1;
	$ThemeIsDark{'colorforth'}              = 1;
	$ThemeIsDark{'darcula'}                 = 1;
	$ThemeIsDark{'dracula'}                 = 1;
	$ThemeIsDark{'duotone-dark'}            = 1;
	$ThemeIsDark{'duotone-light'}           = 0;
	$ThemeIsDark{'eclipse'}                 = 0;
	$ThemeIsDark{'elegant'}                 = 0;
	$ThemeIsDark{'erlang-dark'}             = 1;
	$ThemeIsDark{'gruvbox-dark'}            = 1;
	$ThemeIsDark{'hopscotch'}               = 1;
	$ThemeIsDark{'icecoder'}                = 1;
	$ThemeIsDark{'idea'}                    = 0;
	$ThemeIsDark{'isotope'}                 = 1;
	$ThemeIsDark{'juejin'}                  = 0;
	$ThemeIsDark{'lesser-dark'}             = 1;
	$ThemeIsDark{'liquibyte'}               = 1;
	$ThemeIsDark{'lucario'}                 = 1;
	$ThemeIsDark{'material'}                = 1;
	$ThemeIsDark{'material-darker'}         = 1;
	$ThemeIsDark{'material-ocean'}          = 1;
	$ThemeIsDark{'material-palenight'}      = 1;
	$ThemeIsDark{'mbo'}                     = 1;
	$ThemeIsDark{'mdn-like'}                = 0;
	$ThemeIsDark{'midnight'}                = 1;
	$ThemeIsDark{'monokai'}                 = 1;
	$ThemeIsDark{'moxer'}                   = 1;
	$ThemeIsDark{'neat'}                    = 0;
	$ThemeIsDark{'neo'}                     = 0;
	$ThemeIsDark{'night'}                   = 1;
	$ThemeIsDark{'nord'}                    = 1;
	$ThemeIsDark{'oceanic-next'}            = 1;
	$ThemeIsDark{'panda-syntax'}            = 1;
	$ThemeIsDark{'paraiso-dark'}            = 1;
	$ThemeIsDark{'paraiso-light'}           = 0;
	$ThemeIsDark{'pastel-on-dark'}          = 1;
	$ThemeIsDark{'railscasts'}              = 1;
	$ThemeIsDark{'rubyblue'}                = 1;
	$ThemeIsDark{'seti'}                    = 1;
	$ThemeIsDark{'shadowfox'}               = 1;
	$ThemeIsDark{'solarized'}               = 1;
	$ThemeIsDark{'ssms'}                    = 0;
	$ThemeIsDark{'the-matrix'}              = 1;
	$ThemeIsDark{'tomorrow-night-bright'}   = 1;
	$ThemeIsDark{'tomorrow-night-eighties'} = 1;
	$ThemeIsDark{'twilight'}                = 1;
	$ThemeIsDark{'vibrant-ink'}             = 1;
	$ThemeIsDark{'xq-dark'}                 = 1;
	$ThemeIsDark{'xq-light'}                = 0;
	$ThemeIsDark{'yeti'}                    = 0;
	$ThemeIsDark{'yonce'}                   = 1;
	$ThemeIsDark{'zenburn'}                 = 1;
}
}    ##### Theme dark vs light

{ ##### Internal Links
my $line;
my $len;

# These replacements are more easily done in reverse order to avoid throwing off the start/end.
my @repStr;    # new link, eg <a href="#Header_within_doc">#Header within doc</a>
my @repLen;    # length of substr to replace in line, eg length('#Header within doc')
my @repStartPos
	;    # where header being replaced starts, eg zero-based positon of '#' in '#Header within doc'

# AddInternalLinksToLine
# Turn mention of a header within a txt file into a link.
# Called only for .txt files, see GetPrettyTextContents() above.
# Header mentions must be enclosed in "", and can be either the
# actual text of the header or the boiled-down anchor (spaces -> underscores etc) eg:
# "Header name" "Header_name".
# A previous pass through the text has made note of headers, so we just need to check
# quoted text against a hash of headers to see if one is mentioned. After "boiling down"
# the header mention first, as mentioned.
# Skip existing links to anchors in other files. This check is needed only
# after a potential header has been found.
# Any found mention of a header, such as "Header within doc", is turned into a link
# <a href="#Header_within_doc">Header within doc</a>.
sub AddInternalLinksToLine {
	my ($txtR) = @_;

	# Skip any line that has a header element <h1> <h2> etc or doesn't have a header delimiter.
	if (index($$txtR, '><h') > 0 || (index($$txtR, '"') < 0 && index($$txtR, '[') < 0))
		{
		return;
		}

	# Init variables with "Internal Links" scope.
	$line   = $$txtR;
	$len    = length($line);
	@repStr = ();             # new link, eg <a href="#Header_within_doc">#Header within doc</a>
	@repLen = ();             # length of substr to replace in line, eg length('#Header within doc')
	@repStartPos = ()
		; # where header being replaced starts, eg zero-based positon of '#' in '#Header within doc'

	EvaluateInternalLinkCandidates();

	# Do all reps in reverse order at end.
	my $numReps = @repStr;
	if ($numReps)
		{
		for (my $i = $numReps - 1 ; $i >= 0 ; --$i)
			{
			substr($line, $repStartPos[$i], $repLen[$i], $repStr[$i]);
			}
		$$txtR = $line;
		}

	# Repeat for [](#) style header links.
	$line   = $$txtR;
	$len    = length($line);
	@repStr = ();             # new link, eg <a href="#Header_within_doc">#Header within doc</a>
	@repLen = ();             # length of substr to replace in line, eg length('#Header within doc')
	@repStartPos = ();
	EvaluateInternalMarkdownSectionLinks();
	# Do all reps in reverse order at end.
	$numReps = @repStr;
	if ($numReps)
		{
		for (my $i = $numReps - 1 ; $i >= 0 ; --$i)
			{
			# substr($line, $pos, $srcLen, $repString);
			substr($line, $repStartPos[$i], $repLen[$i], $repStr[$i]);
			}
		$$txtR = $line;
		}
}

# Look for heading in double quotes, turn into a link.
sub EvaluateInternalLinkCandidates {
	while ($line =~ m!([^=]"([^"]+)")!g)
		{
		my $captured         = $1;
		my $charBefore       = substr($captured, 0, 1);
		my $linkCandidate    = $2;
		my $repLength        = $+[0] - $-[0];                       #length($captured);
		my $repStartPosition = $-[0];
		my $potentialID      = GFMSectionLink($linkCandidate, 1);
		my $haveLineNumber   = 0;

		if ($potentialID ne '' || ($haveLineNumber = $linkCandidate =~ m!^\d+$!))
			{
			my $replacementAnchor = '';
			if ($haveLineNumber)
				{
				$replacementAnchor = $charBefore
					. "<a href=\"#$linkCandidate\" onclick='reJumpToLineNumber($linkCandidate, 0);'>\"$linkCandidate\"</a>";
				}
			else
				{
				$replacementAnchor =
					$charBefore . "<a href=\"#$potentialID\">\"$linkCandidate\"</a>";
				}

			push @repStr,      $replacementAnchor;
			push @repLen,      $repLength;
			push @repStartPos, $repStartPosition;
			}

		}
}

sub EvaluateInternalMarkdownSectionLinks {
	while ($line =~ m!\[([^\]]+)]\(#([^)]+)\)!g)
		{
		my $textToShow    = $1;
		my $linkCandidate = $2;
		my $potentialID   = GFMSectionLink($linkCandidate, 1);
		# Revision, allow any old text if it's not a known table of contents entry,
		# to allow for custom anchors. This is how GFM does it.
		if ($potentialID eq '')
			{
			$potentialID = $linkCandidate;
			}
		if ($potentialID ne '')
			{
			my $replacementAnchor = "<a href=\"#$potentialID\">$textToShow</a>";
			my $repLength         = length($textToShow) + length($linkCandidate) + 5;
			my $repStartPosition  = $-[0];
			push @repStr,      $replacementAnchor;
			push @repLen,      $repLength;
			push @repStartPos, $repStartPosition;
			}
		}
}

# NO LONGER USED.
sub InsideExistingAnchor {
	my ($delimiter, $currentPos) = @_;
	my $insideExistingAnchor = 0;

	# Is there an anchor on the line, when delimiter is '#'?
	if ($delimiter eq '#' && index($line, '<a') > 0)
		{
		# Does the anchor enclose the header mention?
		#<a href="http://192.168.0.3:43129/?href=c:/perlprogs/mine/notes/server swarm.txt#Set_HTML" target="_blank">server swarm.txt#Set_HTML</a>
		# Look ahead for either '<a ' or '</a>, and if '</a>' is seen first
		# then it's inside an anchor.
		# If it's in the href, it will be preceded immediately by a port number.
		# If it's displayed as the anchor content, it will be preceded immediately
		# by a file extension.
		my $nextAnchorStartPos = index($line, '<a ',  $currentPos);
		my $nextAnchorEndPos   = index($line, '</a>', $currentPos);
		if ($nextAnchorEndPos >= 0
			&& ($nextAnchorStartPos < 0 || $nextAnchorEndPos < $nextAnchorStartPos))
			{
			$insideExistingAnchor = 1;
			}
		}

	return ($insideExistingAnchor);
}
}    ##### Internal Links

# Handle 'signal=reindex' or 'filepathsconsolidated' from intramine_filewatcher.pl, call
# reverse_filepaths_lite.pm#InitLiteFullPathList() in response.
sub HandleBroadcastRequest {
	my ($obj, $formH, $peeraddress) = @_;
	if (defined($formH->{'signal'}))
		{
		#if ($formH->{'signal'} eq 'reindex')
		if ($formH->{'signal'} eq 'reindex' || $formH->{'signal'} eq 'filepathsconsolidated')
			{
			sleep(1);
			InitLiteFullPathList($fullFilePathListPath);
			}
		}

	return ('OK');
}


# Date time stamp in millisecons.
# See also common.pm#DateSizeString().
sub GetTimeStamp {
	my ($obj, $formH, $peeraddress) = @_;
	my $result = "0";
	if (defined($formH->{'href'}))
		{
		my $filePath = $formH->{'href'};
		my $modDate  = GetFileModTimeWide($filePath);
		$result = $modDate;
		}

	return ($result);
}

sub DiffSpecificsPopup {
	my $result = <<'FINIS';
<div id='uniqueDiffSpecificsOverlay' class='diffOverlay'>
<div class='diffContent' id='diffContentId'>
<button id="closeDiffsButtonId" onclick="closeDiffPopup();">X</button>
<div id='theActualDiffs'>
</div>
</div>
</div>
FINIS

	return ($result);
}

sub UniqueBrowserID {
	++$UniqueBrowserID;
	return ("V$UniqueBrowserID");    # Note the 'V', to distinguish from Editor IDs.
}

############## Video support
# Create a temporary .bat file containing the full path of the video,
# run the .bat file to open the video using default video player.
# chcp 65001 is done first to allow "Unicode" in the path.
# (goto) 2>nul & del \"%~f0\" deletes the bat file after the video player is closed.
# (If delete doesn't happen for some reason, intramine_filewatcher.pl#DeleteOldTempFiles()
# will limit the number of temp files every now and then.)
# Typical .bat file contents:
#    chcp 65001
#    "c:/perlprogs/intramine/test/video/rabbit320 × %.mp4"
#    (goto) 2>nul & del \"%~f0\"
sub ShowVideo {
	my ($obj, $formH, $peeraddress, $clientIsRemote) = @_;
	# Remote video viewing is not (yet) possible.
	if ($clientIsRemote)
		{
		return;
		}

	if (defined($formH->{'href'}))
		{
		$formH->{'FULLPATH'} = $formH->{'href'};
		}

	my $filePath = $formH->{'FULLPATH'};
	my $exists   = FileOrDirExistsWide($filePath);
	if (!$exists)
		{
		$filePath = "Error, |$filePath| not found on disk.\n";
		}
	else
		{
		# Experiment: open video directly in bat file.
		my $proc;
		my $status      = '';                                                           # Not used
		my $batContents = "chcp 65001\n\"$filePath\"\n(goto) 2>nul & del \"%~f0\"\n";
		my $tempBatPath = TempVideoPath('bat');
		WriteUTF8FileWide($tempBatPath, $batContents);
		# Run the .bat file.
		Win32::Process::Create($proc, $ENV{COMSPEC}, "/c \"$tempBatPath\" >nul", 0, 0, ".")
			|| ($status = Win32::FormatMessage(Win32::GetLastError()));
		}
}

# Make up a file path, hiding the file in IntraMine's Log folder.
sub TempVideoPath {
	my ($extNoPeriod)  = @_;
	my $LogDir         = FullDirectoryPath('LogDir');
	my $basePath       = $LogDir . 'temp/tempvideo';
	my $randomInteger2 = random_int_between(1001, 60000);
	my $tempVideoPath  = $basePath . time . $randomInteger2 . '.' . $extNoPeriod;
	return ($tempVideoPath);
}

# Some of the code below opens a video in the browser, not currently used.

# Not used
sub VideoFileTemplate {
	my $theBody = <<'FINIS';
<!doctype html>
<html lang="en">
<head>
<meta http-equiv="content-type" content="text/html; charset=utf-8">
<title>XTITLEX</title>
</head>
<body>
<h2>XTITLEHEADERX</h2>
XFILECONTENTSX
</body></html>
FINIS

	return ($theBody);
}

# Not used
sub VideoElement {
	my ($filePath) = @_;

	my $theBody = <<'FINIS';
<video controls>
  <source src="XFILEPATHX"XMIMETYPEX />
  <p>Sorry, your browser doesn't support this video.</p>
</video>
FINIS

	$filePath =~ s!\\!/!g;
	$theBody  =~ s!XFILEPATHX!$filePath!;
	my $mimeType    = VideoMimeTypeForPath($filePath);
	my $mimeTypeAtt = '';
	if ($mimeType ne '')
		{
		$mimeTypeAtt = " type='$mimeType'";
		}
	$theBody =~ s!XMIMETYPEX!$mimeTypeAtt!;

	return ($theBody);
}

# Not used
sub VideoMimeTypeForPath {
	my ($filePath) = @_;
	my $mimeType = '';

	$filePath =~ m!\.([^.]+)$!;
	my $ext = $1;
	$ext ||= '';

	if (defined($VideMimeTypeForExtension{$ext}))
		{
		$mimeType = $VideMimeTypeForExtension{$ext};
		}

	return ($mimeType);
}

# Not used
sub SaveTempVideoFile {
	my ($theBody)      = @_;
	my $LogDir         = FullDirectoryPath('LogDir');
	my $basePath       = $LogDir . 'temp/tempvideo';
	my $randomInteger2 = random_int_between(1001, 60000);
	my $tempVideoPath  = $basePath . time . $randomInteger2 . '.html';
	WriteBinFileWide($tempVideoPath, $theBody);
	return ($tempVideoPath);
}

# Not used
sub OpenTempVideoFile {
	my ($tempVideoPath) = @_;
	my $proc;
	my $status = '';

	Win32::Process::Create($proc, $ENV{COMSPEC}, "/c $tempVideoPath", 0, 0, ".")
		|| ($status = Win32::FormatMessage(Win32::GetLastError()));
}
