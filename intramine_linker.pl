# intramine_linker.pl: IntraMine's autolinker (in combination with reverse_filepaths.pm).
# Pass in plain text containing mentions of other files, and get back either:
# text with links - see NonCmLinks()
# or a JSON summary of the links that can be used to create an overlay for CodeMirror
# - see CmLinks().
# File and web links are handled, "internal" links within a document are done
# in intramine_viewer.pl.
# FullPathForPartial() will return its best guess at a full path, given a single partial path
# (use when there is no relevant "context").
#
# See also Documentation/Linker.html.
#
# Links suported here:
# - FLASH links: if you type just a file name in a text file or a source file,
#    IntraMine will link it to the closest known instance of that file, from amongst
#    all the files of interest to you. Links to locations within files are also
#    supported, such as "Linker.html#What the Linker does differently" or
#    reverse_filepaths.pm#FullPathInContextNS().
# - web links: http(s), eg https://www.google.com, [Goggle](https://www.google.com)
# - Perl module links eg "use X::Y;"
#
# A "partial path" is a file name with extension) preceded by zero or more directory
# names, in any order, not necessariy consecutive, with slashes after each directory name
# (and of course a drive name can be supplied). For example, if
# C:/projects/project51/src/run.cpp
# is the desired path, then the partial path could be
# run.cpp or projects/run.cpp or C:/run.cpp or project51/projects.cpp etc.
#
# FLASH links also use the notion of "context directory", the location of the file
# mentioning the partial path. You might for example be writing
# in project51/docs/Log_Sept_20201.txt and type in "run.cpp": if there are several
# run.cpp files in your indexed folders, then the run.cpp closest to the Log_Sept_20201.txt
# will be chosen for the link - in the above example, that would be project51/src/run.cpp.

# This server is a second level server without any displayed interface, and all calls
# to retrieve links are done with JavaScript in the Viewer and Files servers.
# In the Viewer service's front end JavaScript:
# - To trace CodeMirror autolinks, start with cmAutoLinks.js#addAutoLinks(), which ends up
# calling back to CmLinks() via "req=cmLinks".
# - To trace non-CodeMirror (mainly .txt and Perl) links, start with autoLinks.js#addAutoLinks(),
#  which ends up calling back to NonCmLinks() via "req=nonCmLinks".
# In the Files service's front end JavaScript:
# - FullPathForPartial() is called by files.js#openAutoLink(), via "req=autolink".

# perl C:\perlprogs\intramine\intramine_linker.pl

use strict;
use warnings;
use utf8;
use FileHandle;
use Encode;
use Encode::Guess;
use HTML::Entities;
use URI::Escape;
use Time::HiRes   qw ( time );
use JSON::MaybeXS qw(encode_json);
use Win32;
use Path::Tiny qw(path);
use lib path($0)->absolute->parent->child('libs')->stringify;
use common;
use swarmserver;
use reverse_filepaths;
use win_wide_filepaths;
use ext;    # for ext.pm#IsTextExtensionNoPeriod() etc.
use intramine_glossary;
use intramine_spellcheck;
use elasticsearch_find_def;
use preserve_sups;

Encode::Guess->add_suspects(qw/iso-8859-1/);

binmode(STDOUT, ":encoding(UTF-8)");
Win32::SetConsoleCP(65001);

$| = 1;

my $PAGENAME    = '';
my $SHORTNAME   = '';
my $server_port = '';
my $port_listen = '';
SSInitialize(\$PAGENAME, \$SHORTNAME, \$server_port, \$port_listen);

# For calling a service by its Short name.
my $VIEWERNAME = CVal('VIEWERSHORTNAME');
my $EDITORNAME = CVal('EDITORSHORTNAME');
my $OPENERNAME = CVal('OPENERSHORTNAME');
my $FILESNAME  = CVal('FILESSHORTNAME');
my $VIDEONAME  = CVal('VIDEOSHORTNAME');

# Common locations for images.
my $IMAGES_DIR        = FullDirectoryPath('IMAGES_DIR');
my $COMMON_IMAGES_DIR = CVal('COMMON_IMAGES_DIR');
if (FileOrDirExistsWide($COMMON_IMAGES_DIR) != 2)
	{
	#Monitor("No common images dir, setting \$COMMON_IMAGES_DIR to ''\n");
	$COMMON_IMAGES_DIR = '';
	}
# Edit control.
my $UseAppForLocalEditing  = CVal('USE_APP_FOR_EDITING');
my $UseAppForRemoteEditing = CVal('USE_APP_FOR_REMOTE_EDITING');
my $AllowLocalEditing      = CVal('ALLOW_LOCAL_EDITING');
my $AllowRemoteEditing     = CVal('ALLOW_REMOTE_EDITING');

# Go to definition (in the Viewer).
my $DoGo2Def = CVal('GOTODEFINITION');
if ($DoGo2Def eq '1')
	{
	$DoGo2Def = 1;
	}
else
	{
	$DoGo2Def = 0;
	}
my $GoToLinksMax = CVal('GO2LINKSMAX');
if ($GoToLinksMax !~ m!^\d+$!)
	{
	$GoToLinksMax = 8;
	}

# Preferred extensions, for Go to definition
my $preferred           = CVal('PREFERRED_EXTENSIONS');
my @preferredExtensions = split(/,/, $preferred);

my $kLOGMESSAGES     = 0;    # 1 == Log Output() messages
my $kDISPLAYMESSAGES = 0;    # 1 == print messages from Output() to console window
# Log is at logs/IntraMine/$SHORTNAME $port_listen datestamp.txt in the IntraMine folder.
# Use the Output() sub for routine log/print.
StartNewLog($kLOGMESSAGES, $kDISPLAYMESSAGES);

Output("Starting $SHORTNAME on port $port_listen\n\n");

# Actions. Respond to requests for links, from CodeMirror views, text views, and the Files page.
my %RequestAction;
$RequestAction{'signal'}      = \&HandleBroadcastRequest;    # signal=reindex or folderrenamed
$RequestAction{'req|cmLinks'} = \&CmLinks;    # req=cmLinks... - linking for CodeMirror files
$RequestAction{'req|nonCmLinks'} =
	\&NonCmLinks;                             # req=nonCmLinks... - linking for non-CodeMirror files
$RequestAction{'req|autolink'} = \&FullPathForPartial;    # req=autolink&partialpath=...
$RequestAction{'req|defs'}     = \&Go2;                   # req=defs, find definitions and mentions
$RequestAction{'req|addtodictionary'}  = \&AddToDictionary;       # req=addtodictionary
$RequestAction{'req|gitdiffs'}         = \&CmChangedLines;        # req=gitdiffs
$RequestAction{'req|specificgitdiffs'} = \&CmSpecificGitDiffs;    # req=specificgitdiffs
$RequestAction{'/test/'}               = \&SelfTest;              # Ask this server to test itself.

# List of English words, for spell checking.
my $wordListPath = BaseDirectory() . 'data/EnglishWords.txt';
#Monitor("Loading list of English words for spell checking in .txt files from $wordListPath.\n");
InitDictionary($wordListPath);

# Links to Perl builtins, used by Go2.
my $perlBuiltinsPath = BaseDirectory() . 'data/perlbuiltins.txt';
InitPerlBuiltins($perlBuiltinsPath);

# Start up db for tracking deleted files.
InitDeletesDB();

# For "Go to definition", an ElasticSearch definition finder. This is
# set properly in callbackInitPathsAndGlossary().
my $ElasticSearcher = '';

# Over to swarmserver.pm. The callback sub loads in a hash of full paths for partial paths,
# which can take some time.
MainLoop(\%RequestAction, undef, undef, \&callbackInitPathsAndGlossary);

################### subs

# Generic 'signal' handler, 'signal=reindex' means that
# new files have come along, so incorporate them into full path and partial path
# lists, for putting in file links with AddFileWebAndFileLinksToLine() etc.
# See reverse_filepaths.pm#LoadIncrementalDirectoryFinderLists().
# The list of new files is in C:/fwws/fullpaths2.log.
# 'signal=folderrenamed' means a folder has been renamed (and so potentially
# many full paths could change).
sub HandleBroadcastRequest {
	my ($obj, $formH, $peeraddress) = @_;
	if (defined($formH->{'signal'}))
		{
		if ($formH->{'signal'} eq 'reindex')
			{
			Output("Reindexing.\n");
			# Load list of new file paths.
			my $FileWatcherDir = CVal('FILEWATCHERDIRECTORY');
			my $fullFilePathListPath =
				$FileWatcherDir . CVal('FULL_PATH_LIST_NAME');    # .../fullpaths.out
			LoadIncrementalDirectoryFinderLists($fullFilePathListPath);
			LoadAndRemoveDeletesFromHashes();
			}
		elsif ($formH->{'signal'} eq 'folderrenamed')
			{
			Output("Folder renamed, doing maintenance.\n");
			# An arbitrary number of files could have new paths. This is hard to handle.
			# For now, just re-init all the paths. This puts the Linker(s) out of action for
			# a bit, but if two or more instances of this Linker are running then they will
			# be taken out of service for maintenance one at a time.
			# See also intramine_main.pl#BroadcastSignal()
			# and  intramine_main.pl#HandleMaintenanceSignal().
			Monitor(
"Linker on port <$port_listen> is pausing to reload changed paths due to file or folder rename.\n"
			);
			Monitor("  On this server instance only, new read-only views will not be available,\n");
			Monitor("  and autolinks will not be shown in CodeMirror views after scrolling.\n");
			Monitor(
				"  Other Linker instances running will not be affected, and Main will redirect\n");
			Monitor("  requests for links to avoid this Linker while it's busy.\n");
			Monitor("Reloading...\n");

			my $startTime = time;
			ReinitDirFinder();
			RequestBroadcast('signal=backinservice&sender=Linker&respondingto=folderrenamed');
			my $endTime     = time;
			my $elapsedSecs = int($endTime - $startTime + 0.5);
			Monitor("Linker on port $port_listen is back. Update took $elapsedSecs s.\n");
			}
		elsif ($formH->{'signal'} eq 'glossaryChanged')
			{
			my $filePath = defined($formH->{'path'}) ? $formH->{'path'} : 'BOGUS PATH';
			if ($filePath =~ m!glossary\.txt$!i)    # standalone glossary file
				{
				my $context = DirectoryFromPathTS($filePath);
				LoadGlossary($filePath, $context, 1);
				my $contextDir = lc(DirectoryFromPathTS($filePath));
				ForgetDirChecked($contextDir);
				}
			else
				{
				LoadGlossary($filePath);
				}
			}
		elsif ($formH->{'signal'} eq 'dictionaryChanged')
			{
			my $filePath = defined($formH->{'path'}) ? $formH->{'path'} : 'BOGUS PATH';
			my $dict     = DictionaryPath();
			$dict     = lc($dict);
			$filePath = lc($filePath);
			$dict     =~ s!\\!/!g;
			$filePath =~ s!\\!/!g;
			if ($dict eq $filePath)
				{
				Monitor("Dictionary has changed, reloading.\n");
				ReadDictionary();
				Monitor("Dictionary reloaded.\n");
				}
			}
		}

	# Returned value is ignored by broadcaster - this is more of a "UDP"
	# than "TCP" approach to communicating.
	return ('OK');
}

# Load list of all files and directories, and create a hash holding lists of all
# corresponding known full paths for partial paths, for autolinks.
# Also load all glossary entries. And fire up an ElasticSearcher.
sub callbackInitPathsAndGlossary {
	my $FileWatcherDir       = CVal('FILEWATCHERDIRECTORY');
	my $fullFilePathListPath = $FileWatcherDir . CVal('FULL_PATH_LIST_NAME');    # .../fullpaths.out

	# reverse_filepaths.pm#InitDirectoryFinder()
	my $filePathCount = InitDirectoryFinder($fullFilePathListPath);

	LoadAllGlossaryFiles();

	# Also init the definition finder, delayed until here because
	# we need the server address.
	my $esIndexName  = 'intramine';
	my $maxNumHits   = 20;
	my $maxShownHits = $GoToLinksMax;    # Links actually, not hits.

	# TEST ONLY
	#Monitor("Just before ServerAddress\n");
	my $host = ServerAddress();
	# TEST ONLY
	#Monitor("Just AFTER ServerAddress\n");
	my $LogDir                        = FullDirectoryPath('LogDir');
	my $ctags_dir                     = CVal('CTAGS_DIR');
	my $HashHeadingRequireBlankBefore = CVal("HASH_HEADING_NEEDS_BLANK_BEFORE");

	$ElasticSearcher =
		elasticsearch_find_def->new($esIndexName, $maxNumHits, $maxShownHits, $host, $port_listen,
		$VIEWERNAME,           $LogDir, $ctags_dir, $HashHeadingRequireBlankBefore,
		\@preferredExtensions, \&Monitor);

	# A brief delay, sometimes we stall going back to the main loop.
	sleep(1);

	# TEST ONLY
	#Monitor("Just AFTER \$ElasticSearcher init\n");
}

sub LoadAllGlossaryFiles {
	my $glossaryFileName = lc(CVal('GLOSSARYFILENAME'));
	if ($glossaryFileName eq '')
		{
		Monitor(
"WARNING, GLOSSARYFILENAME not found in data/intramine_config_4.txt. No glossaries loaded.\n"
		);
		}
	my $paths = GetAllPathsForFileName($glossaryFileName);
	if ($paths ne '')
		{
		#MonitorMonitor("Loading glossaries...\n");
		LoadAllGlossaries($paths, $IMAGES_DIR, $COMMON_IMAGES_DIR, \&FullPathInContextNS,
			\&BestMatchingFullDirectoryPath);
		}
	else
		{
		#Monitor("No files called $glossaryFileName were found, no glossaries loaded.\n");
		}
}

# Completely reload list of all files and directories. Called by HandleBroadcastRequest() above.
sub ReinitDirFinder {
	my $FileWatcherDir       = CVal('FILEWATCHERDIRECTORY');
	my $fullFilePathListPath = $FileWatcherDir . CVal('FULL_PATH_LIST_NAME');    # .../fullpaths.out
	my $filePathCount =
		ReinitDirectoryFinder($fullFilePathListPath); # reverse_filepaths.pm#ReinitDirectoryFinder()
}

# Call into elasticsearch_find_def.pm to retrieve links to files
# that contain definitions or mentions for the $rawquery word or phrase.
# The $fullPath is needed only for its extension, to determine the language wanted.
# $DoGo2Def is set from 'GOTODEFINITION' in data/intramine_config_8.txt.
sub Go2 {
	my ($obj, $formH, $peeraddress) = @_;
	my $rawquery = defined($formH->{'findthis'}) ? $formH->{'findthis'} : '';
	my $fullPath = defined($formH->{'path'})     ? $formH->{'path'}     : '';
	if ($DoGo2Def == 0 || $rawquery eq '' || $fullPath eq '')
		{
		return ('<p>nope</p>');
		}

	# Check for Perl builtin, for Perl or .txt files. "chomp", "binmode" etc.
	if (HasExtensionForPerlBuiltinLookup($fullPath))
		{
		my $link = LinkForPerlBuiltin($rawquery);
		if ($link ne '')
			{
			my $hintFullEntry = encode_utf8("<p><a href='$link' target='_blank'>$rawquery</a></p>");
			return ($hintFullEntry);
			}
		}

	my $result = $ElasticSearcher->Instances($rawquery, $fullPath);

	return ($result);
}

sub CmChangedLines {
	my ($obj, $formH, $peeraddress) = @_;
	my $result = 'nope';

	if (   defined($formH->{'path'})
		&& defined($formH->{'first'})
		&& defined($formH->{'last'}))
		{
		my $path         = $formH->{'path'};
		my $firstLineNum = $formH->{'first'};
		my $lastLineNum  = $formH->{'last'};
		CmGetSpecifChangesForText($path, $firstLineNum, $lastLineNum, \$result);
		}

	return ($result);
}

# For all files where the view is generated by CodeMirror ("CodeMirror files").
# Get links for all local file, image, and web links in $formH->{'text'}.
# Links are added on demand for visible lines only.
# Invoked by xmlHttpRequest in cmAutoLinks.js#requestLinkMarkup().
#	request.open('get', 'http://' + mainIP + ':' + linkerPort + '/?req=cmLinks'
#	+ '&remote=' + remoteValue + '&allowEdit=' + allowEditValue + '&useApp=' + useAppValue
#	+ '&text=' + encodeURIComponent(visibleText) + '&peeraddress=' + encodeURIComponent(peeraddress)
#	+ '&path=' + encodeURIComponent(thePath) + '&first=' + firstVisibleLineNum + '&last='
#	+ lastVisibleLineNum);
# See CmGetLinksForText() just below.
sub CmLinks {
	my ($obj, $formH, $peeraddress) = @_;
	my $result = 'nope';

	ReportActivity($SHORTNAME);

	if (   defined($formH->{'text'})
		&& defined($formH->{'path'})
		&& defined($formH->{'first'})
		&& defined($formH->{'last'}))
		{
		my $path = lc($formH->{'path'});
		#my $dir = lc(DirectoryFromPathTS($formH->{'path'}));
		my $clientIsRemote = (defined($formH->{'remote'}))    ? $formH->{'remote'}    : '0';
		my $allowEditing   = (defined($formH->{'allowEdit'})) ? $formH->{'allowEdit'} : '0';
		CmGetLinksForText($formH, $path, $clientIsRemote, $allowEditing, \$result);
		}

	return ($result);
}

# For each link, respond with JSON for:
#  - line/col of start of match in text
#  - text in match to be marked up as link (determines line/col of end of match in text also)
#  - type of link: 'web', 'file', 'image'
#  - appropriate content for <a> element for linked file
sub CmGetLinksForText {
	my ($formH, $dir, $clientIsRemote, $allowEditing, $resultR) = @_;
	my $text         = $formH->{'text'};
	my $firstLineNum = $formH->{'first'};
	my $lastLineNum  = $formH->{'last'};
	my $json         = '';               # JSON string for this replaces $$resultR if $numLinksFound
	my @links;    # This array holds (object) contents of what in JS will be resp.arr[].
	my $serverAddr    = ServerAddress();
	my $checkSpelling = (defined($formH->{'spellcheck'})) ? $formH->{'spellcheck'} : 0;
	if ($checkSpelling eq 'true')
		{
		$checkSpelling = 1;
		}
	else
		{
		$checkSpelling = 0;
		}

	AddWebAndFileLinksToVisibleLinesForCodeMirror(
		$text,        $firstLineNum,   $dir,          \@links, $serverAddr,
		$server_port, $clientIsRemote, $allowEditing, $checkSpelling
	);

	my $numLinksFound = @links;
	if ($numLinksFound)
		{
		my %arrHash;
		$arrHash{'arr'} = \@links;
		$json = \%arrHash;
		#####$$resultR = uri_escape_utf8(encode_json($json));
		$$resultR = encode_json($json);
		}
}

# For non-CodeMirror files.
# Add links for all local file, image, and web links in $formH->{'text'}.
# Links are added on demand for visible lines only.
# Invoked by xmlHttpRequest in autoLinks.js#requestLinkMarkup().
# As opposed to CodeMirror views, links are inserted directly in the returned text.
sub NonCmLinks {
	my ($obj, $formH, $peeraddress) = @_;
	my $result = 'nope';

	# TEST ONLY
	#Monitor("NonCmLinks reached.\n");

	ReportActivity($SHORTNAME);

	if (   defined($formH->{'text'})
		&& defined($formH->{'path'})
		&& defined($formH->{'first'})
		&& defined($formH->{'last'}))
		{
		my $path = lc($formH->{'path'});
		#my $dir = lc(DirectoryFromPathTS($formH->{'path'}));
		my ($baseName, $ext) = FileNameProperAndExtensionFromFileName($formH->{'path'});
		$ext = lc($ext);
		my $clientIsRemote = (defined($formH->{'remote'}))       ? $formH->{'remote'}       : '0';
		my $allowEditing   = (defined($formH->{'allowEdit'}))    ? $formH->{'allowEdit'}    : '0';
		my $shouldInline   = (defined($formH->{'shouldInline'})) ? $formH->{'shouldInline'} : '0';
		my $inPopup        = (defined($formH->{'inpopup'}))      ? $formH->{'inpopup'}      : '0';
		GetLinksForText($formH, $path, $ext, $clientIsRemote, $allowEditing, $shouldInline,
			$inPopup, \$result);
		}

	return ($result);
}

sub GetLinksForText {
	my ($formH, $dir, $ext, $clientIsRemote, $allowEditing, $shouldInline, $inPopup, $resultR) = @_;
	my $text = $formH->{'text'};
	#my $firstLineNum = $formH->{'first'};
	#my $lastLineNum = $formH->{'last'};
	my $serverAddr = ServerAddress();

	AddWebAndFileLinksToVisibleLines(
		$text,           $dir,          $ext,          $serverAddr, $server_port,
		$clientIsRemote, $allowEditing, $shouldInline, $inPopup,    $resultR
	);
}

# Called in response to the %RequestAction req=autolink&partialpath=...
# Get best full file path matching 'partialpath'. See reverse_filepaths.pm#FullPathInContextNS().
# This is actually called by the Files page, see files.js#openAutoLinkWithPort().
# Note there is no "context" folder for the provided partial path, so a directory name
# will be needed more often. Eg "main.cpp" might be adequate in a log file when linking to
# the closest instance of main.cpp, but when using the File page's Open dialog then something
# more like project51/main.cpp will be needed.
sub FullPathForPartial {
	my ($obj, $formH, $peeraddress) = @_;
	my $result = 'nope';

	if (defined($formH->{'partialpath'}))
		{
		my $partialPath = $formH->{'partialpath'};
		$partialPath =~ s!\\!/!g;
		my $contextDir = '';
		$result = FullPathInContextNS($partialPath, $contextDir);

		if ($result eq '')    # Special handling for images
			{
			if ($partialPath =~ m!\.(\w\w?\w?\w?\w?\w?\w?)(\#|$)!)
				{
				my $extProper = $1;
				if (IsImageExtensionNoPeriod($extProper))
					{
					my $trimmedCurrentPath = $partialPath;
					$trimmedCurrentPath =~ s!^/!!;

					if (FileOrDirExistsWide($IMAGES_DIR . $trimmedCurrentPath) == 1)
						{
						$result = $IMAGES_DIR . $trimmedCurrentPath;
						}
					elsif ($COMMON_IMAGES_DIR ne ''
						&& FileOrDirExistsWide($COMMON_IMAGES_DIR . $trimmedCurrentPath) == 1)
						{
						$result = $COMMON_IMAGES_DIR . $trimmedCurrentPath;
						}
					}
				}
			}
		}

	if ($result eq '')
		{
		$result = 'nope';
		}
	my $encodedResult = encode_utf8($result);
	return ($encodedResult);
}

{ ##### AutoLink
my $host;
my $port;
my $clientIsRemote;
my $allowEditing;

my $haveRefToText;    # For CodeMirror we get the text not a ref, and this is 0.
my $line;             # Full text of a single line being autolinked
my $revLine;          # $line reversed (used to search backwards from a file extension)
my $contextDir;       # The directory path to the file wanting links
my $len;              # Length of $line.

# In non-CodeMirror files there are <mark> tags around Search highlights.
# We need a version of the line of text that's been stripped of <mark> tags
# for spotting links. $revLine can just be stripped of <mark>s since it's
# only used to spot links. Basically, we need to spot links in the stripped
# version of the line but do the replacements in the original line.
my $lineIsStripped;    # 1 means <mark> tags have been removed from $strippedLine.
my $strippedLine;
my $strippedLen;


# Replacements for discovered links: For text files where replacement is done directly
# in the text, these replacements are more easily done in reverse order to avoid throwing off
# the start/end. For CodeMirror files, reps are done in the JavaScript (using $linksA).
my @repStr;         # Replacement for original text, or overlay text to put over original
my @repLen;         # Length of original text to be replaced (not length of repStr)
my @repStartPos;    # Start position of replacement in original text
my @repLinkType;    # For CodeMirror, 'file', 'web', 'image'
my @linkIsPotentiallyTooLong
	;    # For unquoted links to text headers, we grab 100 chars, which might be too much.

my $longestSourcePath;    # Longest linkable path identified in original text
my $bestVerifiedPath;     # Best full path corresponding to $longestSourcePath

my $shouldInlineImages;   # True = use img element, false = use showhint().

# AddWebAndFileLinksToLine: look for file and web address mentions, turn them into links.
# Does the promised "autolinking", so no quotes etc are needed around file names even if
# the file name contains spaces, and directories in the path are needed only if the file
# name isn't unique and the file being mentioned isn't the "closest" one, where distance
# is measured as the number of directory moves up and down from the referring file to
# the file being mentioned.
# So for example
# mentioning main.cpp is fine if the referring file is proj51/docs/design.txt and the file wanted
# is proj51/src/main.cpp, but if the referring file is somewhere outside the proj51 folder then
# it should be mentioned as eg proj51/main.cpp. See Gloss.txt for more about links.
# One exception, quotes are needed to link to a header within a document. Picking one of my own
# docs as an example, IntraMine Jan 2019.txt becomes a link, but to link to a header within it
# quotes are needed: eg "IntraMine Jan 2019.txt#Editor/Opener links in CodeMirror views".
# OK the quotes aren't really needed, but your resulting links will look better if you use them,
# since without the quotes an arbitrary 100 characters will be grabbed as the potential
# header string, leaving it to the receiving end to figure out which header is meant.
# And that leads to a very long underlined link, which looks a bit ugly.
sub AddWebAndFileLinksToLine {
	my (
		$txtR,              $theContextDir,      $theHost,      $thePort,
		$theClientIsRemote, $shouldAllowEditing, $shouldInline, $restrictLinks,
		$currentLineNumber, $linksA
	) = @_;

	if (ref($txtR) eq 'SCALAR')    # REFERENCE to a scalar, so doing text
		{
		$haveRefToText = 1;
		$line          = $$txtR;
		}
	else                           # not a ref (at least it shouldn't be), so doing CodeMirror
		{
		$haveRefToText = 0;
		$line          = $txtR;
		}

	# Init some of the remaining variables with AutoLink scope.
	# (For $revLine and $strippedLine see EvaluateLinkCandidates just below.)
	$contextDir     = $theContextDir;      # Path of directory for file containing the text in $txtR
	$len            = length($line);
	$host           = $theHost;
	$port           = $thePort;
	$clientIsRemote = $theClientIsRemote;
	$allowEditing   = $shouldAllowEditing;
	@repStr         = ();
	@repLen         = ();
	@repStartPos    = ();
	@repLinkType    = ();
	@linkIsPotentiallyTooLong = ();

	$shouldInlineImages = $shouldInline;

	# Look for all of: single or double quoted text, a potential file extension, or a url.
	# Or (added later), a [text](href) with _LB_ for '[', _RP_ for ')' etc as found in POD files.
	EvaluateLinkCandidates($restrictLinks);

	my $numReps = @repStr;
	if ($numReps)
		{
		if ($haveRefToText)
			{
			DoTextReps($numReps, $txtR);
			}    # text
		else     # CodeMirror
			{
			DoCodeMirrorReps($numReps, $currentLineNumber, $linksA);
			}    # CodeMirror
		}    # $numReps
}

# Look for all of: single or double quoted text, a potential file extension, or a url.
# Or (added later), a [text](href) with _LB_ for '[', _RP_ for ')' etc as found in POD files.
sub EvaluateLinkCandidates {
	my ($restrictLinks) = @_;

	my $previousEndPos    = 0;
	my $previousRevEndPos = $len;
	my $haveGoodMatch = 0;  # check-back distance is not adjusted if there is no good current match.

	# Collect positions of quotes and HTML tags (start and end of both start and end tags).
	# And <mark> tags, which can interfere with links.
	GetTagAndQuotePositions($line);
	$lineIsStripped = LineHasMarkTags();    # Stripping <mark> tags happens next.

	# If $line has <mark> tags, create a version stripped of those, for spotting links
	# without having to use a monstrous regex.
	if ($lineIsStripped)
		{
		$strippedLine = $line;
		$strippedLine =~ s!(</?mark[^>]*>)!!g;
		$strippedLen = length($strippedLine);
		$revLine     = scalar reverse($strippedLine);
		}
	else
		{
		$strippedLine = $line;
		$strippedLen  = $len;
		$revLine      = scalar reverse($line);
		}

	# while see quotes or a potential file .extension, or http(s)://
	# or [text](href) with _LB_ for '[', _RP_ for ')' etc. Those are from POD files only.
	# So ok, this is a bit of a beast. Breaking it down:
	# ((\[([^\]]+)]\((https?://[^)]+)\) : [displayed name](URL)
	# (_LB_.+?_RB__LP_.+?_RP_ : ditto, but encoded, _LB_ == Left Bracket etc, POD files only
	# (\"([^"]+)\.\w+([#:][^"]+)?\") : "quoted file specifier", must have file extension
	# (\'([^']+)\.\w+([#:][^']+)?\') : 'quoted file specifier', must have file extension
	# (\"[^"]+\")|(\'[^']+\')		 : "directory" | 'directory'
	# \.(\w\w?\w?\w?\w?\w?\w?)([#:][\w:~-]+)? : unquoted file specifier, must have ext
	# ((https?://([^\s)<\"](?\!ttp:))+)) : web link
	while ($strippedLine =~
m!((\[([^\]]+)]\(([^)]+)\))|(_LB_.+?_RB__LP_.+?_RP_)|(\"([^"]+)\.\w+([#:][^"]+)?\")|(\'([^']+)\.\w+([#:][^']+)?\')|(\"[^"]+\")|(\'[^']+\')|\.(\w\w?\w?\w?\w?\w?\w?)([#:][\w:~-]+)?|((https?://([^\s)<\"](?\!ttp:))+)))!g
		)
		{
		my $startPos = $-[0];    # this does include the '.', beginning of entire match
		my $endPos   = $+[0];    # pos of char after end of entire match
		my $captured =
			$1;    # double-quoted chunk, or extension (plus any anchor), or url or [text](href)
		my $haveTextHref     = (index($captured, '_LB_') == 0);
		my $textHref         = ($haveTextHref) ? $captured : '';
		my $haveMarkdownLink = (defined($3))   ? 1         : 0;    # [...](link...)
		my $doMarkdownLink   = $haveMarkdownLink;
		#my $doMarkdownLink =
		#	($haveMarkdownLink && $haveRefToText);    # otherwise do just the http link part
		my $markdownDisplayText = ($doMarkdownLink) ? $3                                      : '';
		my $markdownLink        = ($doMarkdownLink) ? $4                                      : '';
		my $charBefore          = ($startPos > 0)   ? substr($strippedLine, $startPos - 1, 1) : '';
		my $haveDirSpecifier    = 0;

		$haveGoodMatch = 0;

		# $12, $13: (\"[^"]+\")|(\'[^']+\')
		# These are checked for after other quote patterns, and if triggered
		# we're dealing with a potential directory specifier.
		if (defined($12) || defined($13))
			{
			$haveDirSpecifier = 1;
			}


		my $haveQuotation = ((index($captured, '"') == 0) || (index($captured, "'") == 0));
		my $badQuotation  = 0;
		my $insideID      = 0;
		my $quoteChar     = '';
		my $hasPeriod     = (index($captured, '.') >= 0);

		if ($haveQuotation || $haveDirSpecifier)
			{
			# Check for non-word or BOL before first quote, non-word or EOL after second.
			if ($startPos > 0)
				{
				# Reject if char before first quote is a word char or '='
				# (as in class="...", as found in syntax highlighting etc).
				# For '=', don't mark as bad if $captured contains a '.'
				# (hinting that there might be a file extension in there).
				if ($charBefore !~ m!\W|! || ($charBefore eq '=' && !$hasPeriod))
					{
					$badQuotation = 1;
					}
				else
					{
					# Check we aren't inside a generated header id such as
					# <h3 id="gloss2html.pl#AddWebAndFileLinksToLine()_refactor"...
					if ($haveRefToText)
						{
						if ($startPos >= 7)
							{
							if (substr($strippedLine, $startPos - 3, 3) eq "id=")
								{
								$badQuotation = 1;
								$insideID     = 1;
								}
							}
						elsif ($startPos >= 5)    # Perl line numbers, <td n="1">
							{
							if (substr($strippedLine, $startPos - 2, 2) eq "n=")
								{
								$badQuotation = 1;
								$insideID     = 1;
								}
							}
						}
					}
				}
			if ($endPos < $strippedLen)
				{
				my $charAfter = substr($strippedLine, $endPos, 1);
				# Reject if char after is a word char or '>'
				# (as in class="quoted">).
				if ($charAfter !~ m!\W! || ($charAfter eq '>' && !$hasPeriod))
					{
					$badQuotation = 1;
					}
				}

			# Skip quotes that are inside HTML tags.
			# Is quote at $startPos at a bad position? Skip.
			# Is quote at $endPos at a bad position? Reset to next good position, or skip.
			if (!$hasPeriod)
				{
				if (IsBadQuotePosition($startPos))
					{
					$badQuotation = 1;
					}
				elsif (IsBadQuotePosition($endPos - 1))
					{
					my $nextGoodQuotePos = NextGoodQuotePosition($endPos - 1);
					if ($nextGoodQuotePos >= 0)
						{
						$endPos = $nextGoodQuotePos + 1;
						}
					else
						{
						$badQuotation = 1;
						}
					}
				}

			if (!$badQuotation && !$haveDirSpecifier)
				{
				# Trim quotes and pick up $quoteChar.
				$quoteChar = substr($captured, 0, 1);
				$captured  = substr($captured, 1);
				$captured  = substr($captured, 0, length($captured) - 1);
				}
			}

		if ($badQuotation)
			{
			if ($insideID)
				{
				pos($strippedLine) = $endPos;
				}
			else
				{
				pos($strippedLine) = $startPos + 1;
				}
			}
		else
			{
			my $haveURL = (!$haveTextHref && index($captured, 'http') == 0);
			my $anchorWithNum =
				(!$haveQuotation && !$haveURL && !$haveTextHref && defined($15))
				? $15
				: '';    # includes '#'
						 # Need to sort out actual anchor if we're dealing with a quoted chunk.
			if ($haveQuotation && !$haveURL && !$haveTextHref)
				{
				my $hashPos = index($captured, '#');
				if ($hashPos < 0)
					{
					$hashPos = index($captured, ':');
					}

				if ($hashPos >= 0)
					{
					my $quotePos = index($captured, '"', $hashPos);
					if ($quotePos != $hashPos + 1)
						{
						$anchorWithNum = substr($captured, $hashPos);    # includes '#'
						}
					}
				}
			my $url = $haveURL ? $captured : '';
			my $extProper =
				(!$haveQuotation && !$haveURL && !$haveTextHref && !$haveDirSpecifier)
				? substr($captured, 1)
				: '';
			# Get file extension if it's a quoted chunk (many won't have an extension).
			if ($haveQuotation && !$haveURL && !$haveTextHref)
				{
				my $foundExtension = ExtensionBeforeHashOrEnd($captured);
				if ($foundExtension ne '')
					{
					$extProper = $foundExtension;
					#$extProper = $1;
					}
				}
			if ($anchorWithNum ne '' && !$haveURL && !$haveQuotation && !$haveTextHref)
				{
				my $pos = index($extProper, '#');
				if ($pos < 0)
					{
					$pos = index($extProper, ':');
					}
				$extProper = substr($extProper, 0, $pos);
				}

			# "$haveTextExtension" includes docx|pdf
			my $haveTextExtension =
				(!$haveURL && !$haveTextHref && IsTextDocxPdfExtensionNoPeriod($extProper));
			my $haveImageExtension =
				$haveTextExtension
				? 0
				: (!$haveURL && !$haveTextHref && IsImageExtensionNoPeriod($extProper));
			my $haveVideoExtension =
				(!$haveURL && !$haveTextHref && IsVideoExtensionNoPeriod($extProper));
			my $haveGoodExtension =
				($haveTextExtension || $haveImageExtension || $haveVideoExtension)
				;    # else URL or [text](href)

			my $linkIsMaybeTooLong = 0;

			# Potentially a text file mention or an image.
			if ($haveGoodExtension)
				{
				# Skip video link if client is remote, no way yet to handle that.
				if (!($haveVideoExtension && $clientIsRemote))
					{
					# At the last minute, suppress #anchorWithNum if it has a leading
					# space or tab.
					if (index($anchorWithNum, ' ') == 1 || index($anchorWithNum, "\t") == 1)
						{
						$anchorWithNum = '';
						}
					# If we're looking at something like file.js#fun: trim the ':'.
					elsif ($anchorWithNum ne ''
						&& index($anchorWithNum, ':') == length($anchorWithNum) - 1)
						{
						$anchorWithNum = substr($anchorWithNum, 0, length($anchorWithNum) - 1);
						}
					$haveGoodMatch = RememberTextOrImageOrVideoFileMention(
						$startPos,           $previousRevEndPos,  $captured,
						$extProper,          $haveQuotation,      $haveTextExtension,
						$haveImageExtension, $haveVideoExtension, $quoteChar,
						$anchorWithNum,      $restrictLinks
					);
					}
				}    # if known extension
			elsif ($haveURL)
				{
				# Skip first char if quoted.
				if ($haveQuotation)
					{
					++$startPos;
					}
				RememberUrl($startPos, $haveQuotation, $quoteChar, $url);
				$haveGoodMatch = 1;
				}
			elsif ($haveTextHref)
				{
				RememberTextHref($startPos, $textHref);
				$haveGoodMatch = 1;
				}
			elsif ($haveDirSpecifier)
				{
				$haveGoodMatch = RememberDirMention($startPos, $captured);
				}
			elsif ($haveMarkdownLink)
				{
				if ($doMarkdownLink)
					{
					# A '!' before means it's an image.
					my $isAnImage = ($charBefore eq '!') ? 1 : 0;
					RememberMarkdownLink($startPos, $captured, $markdownDisplayText, $markdownLink,
						$isAnImage);
					$haveGoodMatch = 1;
					}
				else    # Handle like $haveURL using $4
					{
					my $urlStartPos = $startPos + length($3) + 3;    # + name + []()
					RememberUrl($urlStartPos, 0, '', $4);
					$haveGoodMatch = 1;
					}
				}

			if ($haveGoodMatch)
				{
				$previousEndPos    = $endPos;
				$previousRevEndPos = $strippedLen -
					$previousEndPos - 1;    # Limit backwards extent of 2nd and subsequent searches.
				$haveGoodMatch = 0;
				}
			elsif (!$haveGoodMatch && $haveQuotation)
				{
				pos($strippedLine) = $startPos + 1;
				}
			}
		}    # while another extension or url matched
}

# Good extension if period followed by up to 7 word chars
# and then end of string or a  '#'. I tried to replace this
# with a loop and substr(), but it got too complicated.
# 	if ($captured =~ m!\.(\w\w?\w?\w?\w?\w?\w?)(\#|$)!)
# 		$extProper = $1;
sub ExtensionBeforeHashOrEnd {
	my ($captured) = @_;
	my $result = '';

	if ($captured =~ m!\.(\w\w?\w?\w?\w?\w?\w?)([#:]|$)!)
		{
		$result = $1;
		}
	return ($result);
}

# If we can find a valid file mention looking backwards from $startPos, remember its details
# in @repStr, @repLen etc. We go for the longest valid path.
# We're searching backwards for the file name and directories when an extension has
# been spotted.
sub RememberTextOrImageOrVideoFileMention {
	my (
		$startPos,      $previousRevEndPos, $captured,           $extProper,
		$haveQuotation, $haveTextExtension, $haveImageExtension, $haveVideoExtension,
		$quoteChar,     $anchorWithNum,     $restrictLinks
	) = @_;
	my $linkIsMaybeTooLong = 0;

	# To allow for spaces in #anchors where file#anchor hasn't been quoted, grab the
	# 100 chars following '#' here, and sort it out on the other end when going to
	# the anchor. Only for txt files. This looks ugly in the view, alas.
	if ($extProper eq 'txt' && !$haveQuotation && $anchorWithNum ne '')
		{
		my $anchorPosOnLine = $startPos;
		$anchorPosOnLine = index($strippedLine, '#', $startPos);
		if ($anchorPosOnLine < 0)
			{
			$anchorPosOnLine = index($strippedLine, ':', $startPos);
			}

		# TODO if the anchor is a line number just grab the number.
		# (But how to tell a line number from a heading?)
		$anchorWithNum = substr($strippedLine, $anchorPosOnLine, 100);

		# Remove any HTML junk there.
		$anchorWithNum =~ s!\</[A-Za-z]+\>!!g;
		$anchorWithNum =~ s!\<[A-Za-z]+\>!!g;
		$linkIsMaybeTooLong = 1;
		}

	my $fileTail              = '.' . $extProper;
	my $fileTailLength        = length($fileTail);
	my $anchorLength          = length($anchorWithNum);
	my $periodPlusAfterLength = $fileTailLength + $anchorLength;

	$longestSourcePath = '';
	$bestVerifiedPath  = '';

	# Get quotes out of the way first:
	# $haveQuotation: set $longestSourcePath, $bestVerifiedPath, $doingQuotedPath
	# to match approach just below if quote follows an extension mention.
	my $doingQuotedPath = 0;
	if ($haveQuotation)
		{
		my $pathToCheck = $captured;
		my $pos         = index($pathToCheck, '#');
		if ($pos < 0)
			{
			$pos = index($pathToCheck, ':');
			}
		if ($pos > 0)
			{
			$pathToCheck = substr($pathToCheck, 0, $pos);
			}

		my $verifiedPath = '';
		if ($restrictLinks)
			{
			$verifiedPath = RestrictedFullPath($pathToCheck, $contextDir);
			}
		else
			{
			$verifiedPath =
				FullPathInContextNS($pathToCheck, $contextDir);    # reverse_filepaths.pm					}
			}
		if ($verifiedPath ne '')
			{
			$longestSourcePath = $pathToCheck;
			$bestVerifiedPath  = $verifiedPath;
			$doingQuotedPath   = 1;
			}
		}

	my $revPos =
		$strippedLen - $startPos - 1 + 1;  # extra +1 there to skip '.' before the extension proper.

	# Extract the substr to search.
	my $revStrToSearch = substr($revLine, $revPos, $previousRevEndPos - $revPos + 1);

	# Good break points for hunt are [\\/ ], and [*?"<>|\t] end the hunt.
	# For image files only, we look in a couple of standard places for just the file name.
	# This can sometimes be expensive, but we look at the standard locations only until
	# either a slash is seen or a regular mention is found.
	my $checkStdImageDirs     = ($haveImageExtension || $haveVideoExtension) ? 1 : 0;
	my $commonDirForImageName = '';    # Set if image found one of the std image dirs
	my $imageName             = '';    # for use if image found in one of std image dirs

	GetLongestGoodPath($doingQuotedPath, $checkStdImageDirs, $revStrToSearch, $fileTail,
		\$imageName, \$commonDirForImageName, $restrictLinks);

	my $haveGoodMatch = 0;
	if ($longestSourcePath ne '' || $commonDirForImageName ne '')
		{
		my $linkType                 = 'file';    # For CodeMirror
		my $usingCommonImageLocation = 0;
		if ($longestSourcePath eq '')
			{
			$longestSourcePath        = $imageName;
			$usingCommonImageLocation = 1;
			}
		my $repString = '';

		my $repLength = length($longestSourcePath) + $anchorLength;
		if ($haveQuotation)
			{
			$repLength += 2;    # for the quotes
			}

		my $repStartPosition =
			($haveQuotation) ? $startPos : $startPos - $repLength + $periodPlusAfterLength;

		# We are using the "stripped" line here, so recover the start position and length of text
		# to be replaced by adding back the <mark> tags, for use at the displayed link text.
		($repStartPosition, $repLength) = CorrectedPositionAndLength($repStartPosition, $repLength);
		my $displayTextForAnchor = substr($line, $repStartPosition, $repLength);

		if ($haveTextExtension)
			{
			GetTextFileRep($haveQuotation, $quoteChar, $extProper, $longestSourcePath,
				$anchorWithNum, $displayTextForAnchor, \$repString);
			}
		else    # image or video extension
			{
			# For CodeMirror
			if ($haveVideoExtension)
				{
				$linkType = 'video';
				}
			else
				{
				$linkType = 'image';
				}
			GetImageFileRep($haveQuotation, $quoteChar, $usingCommonImageLocation,
				$imageName, $displayTextForAnchor, $haveVideoExtension, \$repString);
			}

		push @repStr,                   $repString;
		push @repLen,                   $repLength;
		push @repStartPos,              $repStartPosition;
		push @linkIsPotentiallyTooLong, $linkIsMaybeTooLong;
		if (!$haveRefToText)
			{
			push @repLinkType, $linkType;
			}
		$haveGoodMatch = 1;
		}

	return ($haveGoodMatch);
}

# If $captured text in quotes can be associated with a full directory path
# by reverse_filepaths.pm#BestMatchingFullDirectoryPath(),
# push a link for it into @repStr etc.
sub RememberDirMention {
	my ($startPos, $captured) = @_;
	my $repLength = length($captured);

	# Adjust position and length of URL as displayed to include any <mark> tags that were stripped.
	($startPos, $repLength) = CorrectedPositionAndLength($startPos, $repLength);

	# Re-get $captured directory for display (including any <mark> elements).
	my $displayedDir = substr($line, $startPos, $repLength);    # was = $url;
	$repLength = length($displayedDir);
	my $haveGoodMatch = 0;

	my $trimmedDirPath = $captured;
	# Trim quotes
	$trimmedDirPath = substr($trimmedDirPath, 1);
	$trimmedDirPath = substr($trimmedDirPath, 0, -1);
	# Change \ to /.
	$trimmedDirPath =~ s!\\!/!g;
	# Remove any starting or trailing slashes.
	$trimmedDirPath =~ s!^/!!;
	$trimmedDirPath =~ s!/$!!;
	# Lower case
	$trimmedDirPath = lc($trimmedDirPath);

	my $directoryPath = BestMatchingFullDirectoryPath($trimmedDirPath, $contextDir);

	if ($directoryPath ne '')
		{
		my $linkType = 'directory';    # For CodeMirror
									   # Show a hint with the dir path.
		my $dirHint =
" onmouseover=\"showhint('<br>$directoryPath<br>&nbsp;', this, event, '500px', false);\"";
		my $repString =
"<a href=\"\" onclick='openDirectory(&quot;$directoryPath&quot;); return false;'$dirHint>$displayedDir</a>";

		#my $repString =
		#"<a href=\"$directoryPath\" onclick=\"openDirectory(this.href); return false;\"$dirHint>$displayedDir</a>";

		push @repStr,                   $repString;
		push @repLen,                   $repLength;
		push @repStartPos,              $startPos;
		push @linkIsPotentiallyTooLong, 0;
		if (!$haveRefToText)
			{
			push @repLinkType, $linkType;
			}
		$haveGoodMatch = 1;
		}

	return ($haveGoodMatch);
}

# Keep looking backwards a word at a time, calling FullPathInContextNS() and noting
# $bestVerifiedPath and $longestSourcePath until beginning of line or double quote is seen.
# The longest good path if any is left in $longestSourcePath.
sub GetLongestGoodPath {
	my ($doingQuotedPath, $checkStdImageDirs, $revStrToSearch, $currentPath,
		$imageNameR, $commonDirForImageNameR, $restrictLinks)
		= @_;
	my $trimmedCurrentPath = $currentPath;
	my $slashSeen          = 0;    # stop checking standard locs for image if a dir slash is seen
	my $checkToEndOfLine   = 0;
	my $currentRevPos      = ($doingQuotedPath) ? -1 : 0;
	my $prevSubRevPos      = 0;
	my $revStrLength       = length($revStrToSearch);

	if (!$revStrLength)
		{
		#Monitor("EARLY RETURN, \$revStrToSearch is empty.\n");
		return;
		}

	# Look for next space or slash or end in the reversed str. We don't go into this loop
	# if balanced quotes around path have been found just above.
	while ($currentRevPos >= 0 || $checkToEndOfLine)
		{
		if ($checkToEndOfLine)
			{
			$currentRevPos = $strippedLen;
			}
		else
			{
			if ($revStrToSearch =~ m!^.{$prevSubRevPos}.*?([ \t/\\,\(<>:|?])!s)
				{
				$currentRevPos = $-[1];

				if ($currentRevPos >= 0)
					{
					my $charSeen = $1;
					# Check for a second slash in $revStrToSearch, signalling a
					# \\host\share... or //host/share... location.
					if ($charSeen eq "/" || $charSeen eq "\\")
						{
						$slashSeen = 1;
						if ($currentRevPos < $strippedLen - 1
							&& substr($revStrToSearch, $currentRevPos + 1, 1) eq $charSeen)
							{
							++$currentRevPos;
							}
						}
					# Pick up drive letter (if any) when see a ':' before line start.
					elsif ($charSeen eq ":")
						{
						if ($currentRevPos < $strippedLen - 1)
							{
							++$currentRevPos;
							}
						}
					}
				}
			else
				{
				$currentRevPos = -1;
				}
			}

		if ($currentRevPos >= 0)
			{
			my $numChars = $currentRevPos - $prevSubRevPos + 1;

			if ($prevSubRevPos + $numChars > $revStrLength - 1)
				{
				$numChars = $revStrLength - $prevSubRevPos;
				# Drop out after this check.
				$currentRevPos = -1;
				}

			# Drop out if there are no more chars to check.
			if ($numChars <= 0)
				{
				last;
				}
			# Pick up next reversed term, including space etc if any.
			my $nextRevTerm = substr($revStrToSearch, $prevSubRevPos, $numChars);

			# Drop out if we see a double quote.
			if (index($nextRevTerm, '"') >= 0)
				{
				last;
				}

			# Reversing puts the matched space etc if any at beginning of $nextTerm.
			my $nextTerm   = scalar reverse($nextRevTerm);
			my $trimOffset = ($checkToEndOfLine) ? 0 : 1;
			# Trim only "stop" characters, space tab etc.
			if ($trimOffset && !IsStopCharacter(substr($nextTerm, 0, 1)))
				{
				$trimOffset = 0;
				}
			my $trimmedNextTerm =
				substr($nextTerm, $trimOffset);    # trim space etc at start, unless checking to end
			$trimmedCurrentPath = $trimmedNextTerm . $currentPath;
			$currentPath        = $nextTerm . $currentPath;

			my $verifiedPath = '';
			# I know this is a bit awkward, but we want to skip illegal file name characters
			# and it's best to avoid a nested regex.
			if (   index($trimmedCurrentPath, '<') < 0
				&& index($trimmedCurrentPath, '>') < 0
				&& index($trimmedCurrentPath, '|') < 0
				&& index($trimmedCurrentPath, '?') < 0)
				{
				if ($restrictLinks)
					{
					$verifiedPath = RestrictedFullPath($trimmedCurrentPath, $contextDir);
					}
				else
					{
					# See reverse_filepaths.pm#FullPathInContextNS().
					$verifiedPath = FullPathInContextNS($trimmedCurrentPath, $contextDir);
					}
				}

			if ($verifiedPath ne '')
				{
				$longestSourcePath = $trimmedCurrentPath;    # This is in the original text
				$bestVerifiedPath  = $verifiedPath;          # This is the corresponding full path
				}
			elsif ($checkStdImageDirs && $longestSourcePath eq '')
				{
				if (FileOrDirExistsWide($IMAGES_DIR . $trimmedCurrentPath) == 1)
					{
					$$imageNameR             = $trimmedCurrentPath;
					$$commonDirForImageNameR = $IMAGES_DIR;
					$bestVerifiedPath        = $$commonDirForImageNameR . $$imageNameR;
					$checkStdImageDirs       = 0;
					}
				elsif ($COMMON_IMAGES_DIR ne ''
					&& FileOrDirExistsWide($COMMON_IMAGES_DIR . $trimmedCurrentPath) == 1)
					{
					$$imageNameR             = $trimmedCurrentPath;
					$$commonDirForImageNameR = $COMMON_IMAGES_DIR;
					$bestVerifiedPath        = $$commonDirForImageNameR . $$imageNameR;
					$checkStdImageDirs       = 0;
					}
				}
			}

		if ($checkToEndOfLine)
			{
			last;
			}
		elsif ($currentRevPos >= 0)
			{
			$prevSubRevPos = $currentRevPos + 1;
			}
		# else we're dropping out of the while soon, but as a last step check the whole line
		elsif (!$checkToEndOfLine)
			{
			$checkToEndOfLine = 1;
			}

		if ($slashSeen)
			{
			$checkStdImageDirs = 0;
			}
		}    # while ($currentRevPos >= 0 ...
}

# A restricted link can be a full path, a file at the top of
# the current context directory, or a file in a known image location.
# This is for links in txt files that have a glossary file at the
# same level, indicating that they will be converted to
# standalone HTML (see gloss2html.pl).
sub RestrictedFullPath {
	my ($pathToCheck, $contextDir) = @_;
	$pathToCheck = lc($pathToCheck);
	$pathToCheck =~ s!\\!/!g;

	if ($pathToCheck !~ m!^//!)
		{
		$pathToCheck =~ s!^/!!;
		}
	my $result = '';

	if (FileOrDirExistsWide($pathToCheck) == 1)
		{
		$result = $pathToCheck;
		}
	elsif (FileOrDirExistsWide($contextDir . $pathToCheck) == 1)
		{
		$result = $contextDir . $pathToCheck;
		}
	elsif (FileOrDirExistsWide($contextDir . 'images/' . $pathToCheck) == 1)
		{
		$result = $contextDir . 'images/' . $pathToCheck;
		}
	elsif (FileOrDirExistsWide($IMAGES_DIR . $pathToCheck) == 1)
		{
		$result = $IMAGES_DIR . $pathToCheck;
		}
	elsif ($COMMON_IMAGES_DIR ne '' && FileOrDirExistsWide($COMMON_IMAGES_DIR . $pathToCheck) == 1)
		{
		$result = $COMMON_IMAGES_DIR . $pathToCheck;
		}

	return ($result);
}

# Stop chars limit search for next word to add to the string being tested as a target specifier.
sub IsStopCharacter {
	my ($char) = @_;
	return (   $char eq ' '
			|| $char eq "\t"
			|| $char eq '/'
			|| $char eq "\\"
			|| $char eq ','
			|| $char eq '('
			|| $char eq '<'
			|| $char eq '>'
			|| $char eq ':'
			|| $char eq '|');
}

# Make viewer and editor links for $bestVerifiedPath, put them in $$repStringR.
sub GetTextFileRep {
	my ($haveQuotation, $quoteChar, $extProper, $longestSourcePath,
		$anchorWithNum, $displayTextForAnchor, $repStringR)
		= @_;

	my $editLink   = '';
	my $viewerPath = $bestVerifiedPath;
	my $editorPath = $bestVerifiedPath;
	$viewerPath =~ s!\\!/!g;

	$viewerPath =~ s!%!%25!g;

	$editorPath = &HTML::Entities::encode($editorPath);

	my $displayedLinkName = $displayTextForAnchor;

	# Change leading ':' to '#' in $anchorWithNum.
	if (index($anchorWithNum, ':') == 0)
		{
		$anchorWithNum = '#' . substr($anchorWithNum, 1);
		}
	# For C++, shorten constructor/destructor anchors.
	if (   $extProper eq 'cpp'
		|| $extProper eq 'cxx'
		|| $extProper eq 'hpp'
		|| $extProper eq 'h'
		|| $extProper eq 'hh'
		|| $extProper eq 'hxx')
		{
		$anchorWithNum = ShortenedClassAnchor($anchorWithNum);
		}


	if ($allowEditing)
		{
		if (!$clientIsRemote || $extProper !~ m!docx|pdf!i)
			{
			$editLink =
"<a href='' class='canedit' onclick=\"editOpen('$editorPath$anchorWithNum'); return false;\">"
				. "<img class='edit_img' src='edit1.png' width='17' height='12'>" . '</a>';
			}
		}


	# Show a hint with the actual full path for the file specifier.
	my $fullPathHint =
		" onmouseover=\"showhint('<br>$viewerPath<br>&nbsp;', this, event, '500px', false);\"";


	my $viewerLink =
"<a href=\"http://$host:$port/$VIEWERNAME/?href=$viewerPath$anchorWithNum\" onclick=\"openView(this.href, '$VIEWERNAME'); return false;\"  target=\"_blank\"$fullPathHint>$displayedLinkName</a>";

	$$repStringR = "$viewerLink$editLink";
}

# "C" being a class name, remove "C::" from #C::C or #C::C() or #C::~C or #C::C().
# Leave other anchors alone.
sub ShortenedClassAnchor {
	my ($anchorWithNum) = @_;
	my $firstColonPos = index($anchorWithNum, ':');

	if ($firstColonPos > 0)
		{
		my $secondColonPos = index($anchorWithNum, ':', $firstColonPos + 1);
		if ($secondColonPos == $firstColonPos + 1)
			{
			my $firstWord  = substr($anchorWithNum, 1, $firstColonPos - 1);
			my $secondWord = substr($anchorWithNum, $secondColonPos + 1);
			my $parensPos  = index($secondWord, '(');
			if ($parensPos > 0)
				{
				$secondWord = substr($secondWord, 0, length($secondWord) - 2);
				}
			my $secondWordToTest = $secondWord;
			if (index($secondWordToTest, '~') == 0)
				{
				$secondWordToTest = substr($secondWordToTest, 1);
				}

			if ($firstWord eq $secondWordToTest)
				{
				$anchorWithNum = '#' . $secondWord;
				}
			}
		}

	return ($anchorWithNum);
}

# Do up a view/hover link for image in $bestVerifiedPath, put that in $$repStringR.
sub GetImageFileRep {
	my ($haveQuotation, $quoteChar, $usingCommonImageLocation, $imageName, $displayTextForAnchor,
		$haveVideoExtension, $repStringR)
		= @_;
	my $serviceName = ($haveVideoExtension) ? $VIDEONAME : $VIEWERNAME;
	if ($haveRefToText)
		{
		$bestVerifiedPath =~ s!%!%25!g;
		$bestVerifiedPath =~ s!\+!\%2B!g;
		if ($shouldInlineImages)
			{
			$bestVerifiedPath =~ s! !__SPCE__!g;
			}
		}
	else
		{
		$bestVerifiedPath =~ s!\\!/!g;
		}

	my $fullPath     = $bestVerifiedPath;
	my $imagePath    = "http://$host:$port/$serviceName/$fullPath";
	my $originalPath = $usingCommonImageLocation ? $imageName : $longestSourcePath;

	my $displayedLinkName = $displayTextForAnchor;

	my $leftHoverImg = "<img src='http://$host:$port/hoverleft.png' width='17' height='12'>"
		;    # actual width='32' height='23'>";
	my $rightHoverImg = "<img src='http://$host:$port/hoverright.png' width='17' height='12'>";

	if ($haveRefToText)    # "text", not CM
		{
		if ($shouldInlineImages && !$haveVideoExtension)
			{
			my $imgPath = "http://$host:$port/$fullPath";
			$$repStringR = "<img src='$imgPath'>";
			}
		else
			{
			if ($haveVideoExtension)
				{
				if (!$clientIsRemote)
					{
					$$repStringR =
"<a href=\"http://$host:$port/$serviceName/?href=$fullPath\" onclick=\"openView(this.href, '$serviceName'); return false;\"  target=\"_blank\">$displayedLinkName</a>";
					}
				}
			else
				{
				$$repStringR =
"<a href=\"http://$host:$port/$serviceName/?href=$fullPath\" onclick=\"openView(this.href, '$serviceName'); return false;\"  target=\"_blank\" onmouseover=\"showhint('<img src=&quot;$imagePath&quot;>', this, event, '500px', true);\">$leftHoverImg$displayedLinkName$rightHoverImg</a>";
				}
			}
		}
	else    # CodeMirror
		{
		$imagePath =~ s!%!%25!g;
		my $imageOpenHref = "http://$host:$port/$serviceName/?href=$fullPath";
		if ($haveVideoExtension)
			{
			if (!$clientIsRemote)
				{
				$$repStringR = "<a href=\"$imageOpenHref\" target='_blank'>$displayedLinkName</a>";
				}
			}
		else
			{
			$$repStringR =
"<a href=\"$imageOpenHref\" target='_blank' onmouseover=\"showhint('<img src=&quot;$imagePath&quot;>', this, event, '500px', true);\">$leftHoverImg$displayedLinkName$rightHoverImg</a>";
			}
		}

}

# Push url details onto @repStr, @repLen etc.
# One exception, if $url is too short to be real then skip it.
sub RememberUrl {
	my ($startPos, $haveQuotation, $quoteChar, $url) = @_;

	my $linkIsMaybeTooLong = 0;
	my $repLength          = length($url);

	# Adjust position and length of URL to include any <mark> tags that were stripped.
	($startPos, $repLength) = CorrectedPositionAndLength($startPos, $repLength);

	# Re-get $url for display (including any <mark> elements).
	my $displayedURL = substr($line, $startPos, $repLength);    # was = $url;
	$repLength = length($displayedURL);

	# Trim any trailing punctuation character from $url - period, comma etc. Typically those are
	# not part of a URL, eg "if you go to http://somewhere.com/things, you will find...".
	# (Only    .^$*+?()[{\|  need escaping in regex outside of a character class, and
	# only  ^-]\  inside one).
	# If it's a quoted chunk, mind you, trust the user.
	if (!$haveQuotation)
		{
		# First trim any trailing "&quot;..." that might have come along for the ride.
		# Along with a few spurious chars, things like |&amp;quot;&gt;'|.
		$url =~ s!\&amp;quot;.?.?.?.?.?$!!;
		$url =~ s![.,:;?\!\)\] \t\-]$!!;
		}

	# Skip this one if it's too short to be a real url. http://a.b is the shortest I think, len 10.
	if (length($url) < 10)
		{
		return;
		}

	if ($haveQuotation)
		{
		$displayedURL = $quoteChar . $displayedURL . $quoteChar;
		$repLength += 2;
		--$startPos;
		}

	my $repString = "<a href='$url' target='_blank'>$displayedURL</a>";

	push @repStr,                   $repString;
	push @repLen,                   $repLength;
	push @repStartPos,              $startPos;
	push @linkIsPotentiallyTooLong, $linkIsMaybeTooLong;
	if (!$haveRefToText)    # CodeMirror
		{
		push @repLinkType, 'web';
		}
}

sub RememberMarkdownLink {
	my ($startPos, $captured, $markdownDisplayText, $markdownLink, $isAnImage) = @_;
	$markdownDisplayText =~ s!'!&#39!g;
	$markdownDisplayText =~ s!"!&quot;!g;

	my $linkProper = $markdownLink;
	my $title      = '';
	if ((index($markdownLink, ' ') > 0)
		&& index($markdownLink, 'http') >= 0)
		# if ((index($markdownLink, ' ') > 0 || index($markdownLink, '%20') > 0)
		# 	&& index($markdownLink, 'http') >= 0)
		{
		my $spacePos = index($markdownLink, ' ');
		# This doesn't work, literal "%20" can be in a file path.
		# if ($spacePos < 0)
		# 	{
		# 	$spacePos = index($markdownLink, '%20');
		# 	}
		$linkProper = substr($markdownLink, 0, $spacePos);
		$title      = substr($markdownLink, $spacePos + 1);
		$title =~ s!'!&#39!g;
		$title =~ s!"!&quot;!g;
		}

	my $repString = '';
	my $repLength = length($captured);

	# Relative link, eg [Contribution guidelines for this project](docs/CONTRIBUTING.md).
	# We turn it into an absolute link and do an EARLY RETURN because I'm lazy today.
	if ($linkProper !~ m!^http!i)
		{
		my $rawTrailer  = '';
		my $rawPosition = -1;
		if (($rawPosition = index($linkProper, '?raw=true')) > 0)
			{
			$rawTrailer = '?raw=true';
			$linkProper = substr($linkProper, 0, $rawPosition);
			}

		# Trim off leading ./ or ../ before looking for the full path.
		my $linkProperNoDotSlash = $linkProper;
		if ($linkProper =~ m!(\.\.?/)(.+)$!)
			{
			$linkProperNoDotSlash = $2;
			}

		my $anchorWithNum = '';
		my $anchorPos     = -1;
		if (!$isAnImage && ($anchorPos = index($linkProperNoDotSlash, '#')) > 0)
			{
			$anchorWithNum        = substr($linkProperNoDotSlash, $anchorPos);
			$linkProperNoDotSlash = substr($linkProperNoDotSlash, 0, $anchorPos);
			}

		$bestVerifiedPath = FullPathInContextNS($linkProperNoDotSlash, $contextDir);

		if ($bestVerifiedPath ne '')
			{
			my $extProper = '';
			if ($bestVerifiedPath =~ m!\.(\w+)$!)
				{
				$extProper = $1;
				}

			if (!$isAnImage)    # note this is based on '!' before []().
				{
				$longestSourcePath = $bestVerifiedPath;
				my $displayTextForAnchor = $markdownDisplayText;
				GetTextFileRep(0, '', $extProper, $longestSourcePath, $anchorWithNum,
					$displayTextForAnchor, \$repString);
				push @repStr,                   $repString;
				push @repLen,                   $repLength;
				push @repStartPos,              $startPos;
				push @linkIsPotentiallyTooLong, 0;
				if (!$haveRefToText)    # CodeMirror
					{
					push @repLinkType, 'file';
					}
				}
			else                        # an image
				{
				GetImageFileRep(0, '', 1, $bestVerifiedPath . $rawTrailer,
					$markdownDisplayText, 0, \$repString);
				push @repStr,                   $repString;
				push @repLen,                   $repLength;
				push @repStartPos,              $startPos;
				push @linkIsPotentiallyTooLong, 0;
				if (!$haveRefToText)
					{
					push @repLinkType, 'image';
					}
				}
			}
		# Return regardless, no path means no link.
		return;
		}

	if ($title ne '')
		{
		if ($isAnImage)
			{
			if ($shouldInlineImages)
				{
				$repString = "<img src='$linkProper' title='$title' alt='$markdownDisplayText' />";
				}
			else
				{
				my $displayedLinkName = $linkProper;
				if ($linkProper =~ m!([^/]+)$!)
					{
					$displayedLinkName = $1;
					if (index($displayedLinkName, '?') > 0)
						{
						my $qpos = index($displayedLinkName, '?');
						$displayedLinkName = substr($displayedLinkName, 0, $qpos);
						}
					}

				# actual width='32' height='23'>";
				my $leftHoverImg =
					"<img src='http://$host:$port/hoverleft.png' width='17' height='12'>";
				my $rightHoverImg =
					"<img src='http://$host:$port/hoverright.png' width='17' height='12'>";

				$repString =
"<a href=\"$linkProper\"  target=\"_blank\" onmouseover=\"showhint('<img src=&quot;$linkProper&quot;>', this, event, '500px', true);\">$leftHoverImg$displayedLinkName$rightHoverImg</a>";
				}
			}
		else
			{
			$repString =
				"<a href='$linkProper' target='_blank' title='$title'>$markdownDisplayText</a>";
			}
		}
	else
		{
		if ($isAnImage)
			{
			if ($shouldInlineImages)
				{
				if ($markdownDisplayText ne '')
					{
					$repString =
"<img src='$linkProper' title='$markdownDisplayText' alt='$markdownDisplayText' />";
					}
				else
					{
					$repString = "<img src='$linkProper' alt='$markdownDisplayText' />";
					}
				}
			else
				{
				my $displayedLinkName = $linkProper;
				if ($linkProper =~ m!([^/]+)$!)
					{
					$displayedLinkName = $1;
					if (index($displayedLinkName, '?') > 0)
						{
						my $qpos = index($displayedLinkName, '?');
						$displayedLinkName = substr($displayedLinkName, 0, $qpos);
						}
					}

				# actual width='32' height='23'>";
				my $leftHoverImg =
					"<img src='http://$host:$port/hoverleft.png' width='17' height='12'>";
				my $rightHoverImg =
					"<img src='http://$host:$port/hoverright.png' width='17' height='12'>";

				$repString =
"<a href=\"$linkProper\"  target=\"_blank\" onmouseover=\"showhint('<img src=&quot;$linkProper&quot;>', this, event, '500px', true);\">$leftHoverImg$displayedLinkName$rightHoverImg</a>";
				}
			}
		else
			{
			$repString = "<a href='$linkProper' target='_blank'>$markdownDisplayText</a>";
			}
		}

	push @repStr,                   $repString;
	push @repLen,                   $repLength;
	push @repStartPos,              $startPos;
	push @linkIsPotentiallyTooLong, 0;
	if (!$haveRefToText)    # CodeMirror
		{
		push @repLinkType, 'web';
		}

}

# For [text](href) links, present in POD text only.
# We want the href from the (stripped) $textHref as passed in,
# and the display text from the corrected version of $textHref.
# Text comes in here as _LB_ text proper _RB_,
# href as _LP_ href proper _RP_.
sub RememberTextHref {
	my ($startPos, $textHref) = @_;
	my $repLength = length($textHref);

	# First extract a good href.
	my $leftIdx = index($textHref, '_LP_');
	$leftIdx += length('_LP_');
	my $rightIdx = index($textHref, '_RP_');
	my $href     = substr($textHref, $leftIdx, $rightIdx - $leftIdx);

	# "$href" can in fact be an href or an id, and starts with "href="
	# or "id=", which needs removing.
	my $attrName = 'href';
	if (index($href, 'href=') == 0)
		{
		$href = substr($href, 5);
		}
	elsif (index($href, 'id=') == 0)
		{
		$href     = substr($href, 3);
		$attrName = 'id';
		}
	# else treat as an href, without the leading 'href=';

	# Adjust position and length of URL to include any <mark> tags that were stripped.
	($startPos, $repLength) = CorrectedPositionAndLength($startPos, $repLength);

	# Get display text from the corrected version of $textHref.
	my $correctTextHref = substr($line, $startPos, $repLength);
	$leftIdx = index($correctTextHref, '_LB_');
	$leftIdx += length('_LB_');
	$rightIdx = index($correctTextHref, '_RB_');
	my $displayedText = substr($correctTextHref, $leftIdx, $rightIdx - $leftIdx);

	# Leave out target='_blank' if it's an internal link (href starts with '#')
	# or an id.
	my $isInternal = (index($href, '#') == 0 || $attrName eq 'id');

	my $repString =
		($isInternal)
		? "<a $attrName='$href'>$displayedText</a>"
		: "<a $attrName='$href' target='_blank'>$displayedText</a>";

	push @repStr,                   $repString;
	push @repLen,                   $repLength;
	push @repStartPos,              $startPos;
	push @linkIsPotentiallyTooLong, 0;
	if (!$haveRefToText)    # CodeMirror (not needed at present, CM doesn't see this sort of thing)
		{
		push @repLinkType, 'web';
		}
}

# Non-CodeMirror, replacements of file/url mentions with links are done straight in the text.
# Do all reps in reverse order for text, so as to not throw off positions.
sub DoTextReps {
	my ($numReps, $txtR) = @_;

	for (my $i = $numReps - 1 ; $i >= 0 ; --$i)
		{
		if ($i > 0 && $linkIsPotentiallyTooLong[$i - 1])
			{
			# Avoid overlap of replacements.
			# If repstart [$i] is greater that [$i-1] end, shorten [$i-1].
			if ($repStartPos[$i] <= $repStartPos[$i - 1] + $repLen[$i - 1])
				{
				my $amtToLeave = $repStartPos[$i] - $repStartPos[$i - 1] - 1;
				$repLen[$i - 1] = $amtToLeave;
				if ($repLen[$i - 1] <= 0)
					{
					$repLen[$i - 1] = 0;
					}
				else
					{
					# Need to shorten text inside repStr <a>.this</a>
					if ($repStr[$i - 1] =~ m!^(\<a([^>]+)\>)(.+)$!)
						{
						my $anchorStart  = $1;
						my $remainder    = $3;
						my $anchorEndPos = rindex($remainder, "</a>");
						if ($anchorEndPos > 0)
							{
							my $anchortext = substr($remainder, 0, $anchorEndPos);
							$remainder =~ s!\<span class\=\"noshow\"\>\<\/span\>!!g;
							$remainder = substr($remainder, 0, $amtToLeave);
							# Put $repStr[$i-1] back together.
							$repStr[$i - 1] = $anchorStart . $remainder . "</a>";
							}
						}
					}
				}
			}
		if ($repLen[$i] > 0)
			{
			if (RepIsInsideAnchorOrImage($repStartPos[$i], $repLen[$i]))
				{
				$repLen[$i] = 0;
				}
			}
		}

	# Second pass, just do the replacements.
	for (my $i = $numReps - 1 ; $i >= 0 ; --$i)
		{
		if ($repLen[$i] > 0)
			{
			# substr($line, $pos, $srcLen, $repString);
			substr($line, $repStartPos[$i], $repLen[$i], $repStr[$i]);
			}
		}

	$$txtR = $line;
}

# Links for CodeMirror files are done in JavaScript. Here we supply details such as
# line/column of start of link, the text to mark up, and the actual link. The links are
# overlaid on the text rather than replacing the text.
# See CmLinks() above.
sub DoCodeMirrorReps {
	my ($numReps, $currentLineNumber, $linksA) = @_;

	for (my $i = 0 ; $i < $numReps ; ++$i)
		{
		# Avoid overlap of replacements.
		if ($i < $numReps - 1 && $linkIsPotentiallyTooLong[$i])
			{
			if ($repStartPos[$i] + $repLen[$i] >= $repStartPos[$i + 1])
				{
				my $amtToLeave = $repStartPos[$i + 1] - $repStartPos[$i] - 1;
				$repLen[$i] = $amtToLeave;
				if ($repLen[$i] > 0)
					{
					# Need to shorten text inside $repStr, <a...>this text</a>
					if ($repStr[$i] =~ m!^(\<a([^>]+)\>)(.+)$!)
						{
						my $anchorStart  = $1;
						my $remainder    = $3;
						my $anchorEndPos = rindex($remainder, "</a>");
						if ($anchorEndPos > 0)
							{
							my $anchortext = substr($remainder, 0, $anchorEndPos);
							$remainder =~ s!\<span class\=\"noshow\"\>\<\/span\>!!g;
							$remainder = substr($remainder, 0, $amtToLeave);
							# Put $repStr[$i] back together.
							$repStr[$i] = $anchorStart . $remainder . "</a>";
							}
						}
					}
				}
			}
		if ($repLen[$i] > 0)
			{
			my $nextLinkPos = @$linksA;
			$linksA->[$nextLinkPos]{'lineNumInText'} = $currentLineNumber;
			$linksA->[$nextLinkPos]{'columnInText'}  = $repStartPos[$i];
			$linksA->[$nextLinkPos]{'textToMarkUp'} =
				substr($line, $repStartPos[$i], $repLen[$i]);
			$linksA->[$nextLinkPos]{'linkType'} = $repLinkType[$i];
			$linksA->[$nextLinkPos]{'linkPath'} = $repStr[$i];
			}
		}
}

# If there is '<a' but not '</a>' before, in that order, then we are in an anchor.
# If there is '<img' before but not also '>' before, in that order, then we are in an img.
sub RepIsInsideAnchorOrImage {
	my ($startPos, $len) = @_;
	my $endPos = $startPos + $len - 1;
	my $result =
		(PositionIsInsideAnchorOrImage($startPos) || PositionIsInsideAnchorOrImage($endPos));
	return ($result);
}

sub PositionIsInsideAnchorOrImage {
	my ($startPos) = @_;
	my $result = 0;

	# Anchor check:
	my $hitPos        = 0;
	my $anchorOpenPos = -1;
	while (($hitPos = index($line, '<a', $hitPos)) >= 0)
		{
		if ($hitPos <= $startPos)
			{
			$anchorOpenPos = $hitPos;
			++$hitPos;
			}
		else
			{
			last;
			}
		}

	if ($anchorOpenPos >= 0)
		{
		$hitPos = $anchorOpenPos;
		my $anchorClosePos = -1;
		if (($hitPos = index($line, '</a>', $hitPos)) >= 0)
			{
			if ($hitPos <= $startPos)
				{
				$anchorClosePos = $hitPos;
				}
			}

		if ($anchorClosePos < 0 || $anchorClosePos < $anchorOpenPos)
			{
			$result = 1;
			}
		}

	if (!$result)
		{
		$hitPos = 0;
		my $imageOpenPos = -1;
		while (($hitPos = index($line, '<img', $hitPos)) >= 0)
			{
			if ($hitPos <= $startPos)
				{
				$imageOpenPos = $hitPos;
				++$hitPos;
				}
			else
				{
				last;
				}
			}

		if ($imageOpenPos >= 0)
			{
			$hitPos = $imageOpenPos;
			my $imageClosePos = -1;
			if (($hitPos = index($line, '>', $hitPos)) >= 0)
				{
				if ($hitPos <= $startPos)
					{
					$imageClosePos = $hitPos;
					}
				}

			if ($imageClosePos < 0 || $imageClosePos < $imageOpenPos)
				{
				$result = 1;
				}
			}
		}

	return ($result);
}

# Turn 'use Package::Module;' into a link to cpan. One wrinkle, if it's a local-only module
# then link directly to the module. (This relies on user having indexed the module while
# setting up full text search, but I can't think of a better way.)
# Revision: for CodeMirror, link goes on the Module name only. That's because
# Package, ::, and Module are in separate <spans> and if the entire Package::Module
# is overlaid then we get three separate links.
#
# Perl module link handling
# ---------------------------
# When there's a pause in editing, or a refresh:
# cmAutoLinks.js#addAutoLinks() eventually calls requestLinkMarkupWithPort(), which calls back
# to intramine_linker.pl#CmLinks(), which eventually calls AddModuleLinkToPerlForCodeMirror(),
# and finally addLinkMarkup() adds the returned links.
# When a module link is clicked, fireOneLink() calls fireOnePerlModuleLink(), which dispatches
# based on the "linkType":
# perlModuleCustomEditable	local module, edit allowed
# perlModuleCustomNoEdit		local module, edit not allowed
# perlModuleHaveCpan			installed from cpan, have metacpan link
# perlModuleNoLinks			not present, no links available
# perlModuleOnlyCpan			not installed from cpan, have metacpan link
sub AddModuleLinkToPerlForCodeMirror {
	my ($txt, $dir, $host, $port, $clientIsRemote, $allowEditing, $currentLineNumber, $linksA) = @_;

	# Worth looking only if "use" appears in the text.
	if (index($txt, "use") < 0)
		{
		return;
		}

	my $linkType = 'unknown';

	if ($txt =~
m!^((\s*(use|import)\s+)(\w[0-9A-Za-z_:]+)(;|\s+\"|\s+qw|\s+\'))|((.+?(use|import)\s+)([a-zA-Z][0-9A-Za-z_:]+)(;|\s+\"|\s+qw|\s+\'))!
		)
		{
		my $mid;
		my $midPos;
		my $midLength;
		if (defined($4))
			{
			$mid       = $4;                # the full module name eg "This", or "This::That"
			$midPos    = $-[4];
			$midLength = $+[4] - $midPos;
			}
		else
			{
			$mid       = $9;                # the full module name eg "This", or "This::That"
			$midPos    = $-[9];
			$midLength = $+[9] - $midPos;
			}

		# Avoid doing a single colon, such as use C:/folder. Also skip if an apostrophe
		# follows the $mid module name.
		if (   !(index($mid, ":") > 0 && index($mid, "::") < 0)
			&& !(substr($txt, $midPos + $midLength, 1) eq "'"))
			{
			# Get original text for $mid, with <mark> tags included.
			#($midPos, $midLength) = CorrectedPositionAndLength($midPos, $midLength);
			#my $displayMid = substr($$txtR, $midPos, $midLength);

			$mid = ModuleLink($mid, $mid, $dir, $host, $port, $clientIsRemote, $allowEditing,
				\$linkType);
			if ($midLength > 0)
				{
				# If the text to mark up has a '::', shrink it down to just the Module part
				# after the last '::'.
				my $textToMarkUp  = substr($txt, $midPos, $midLength);
				my $colonPosition = -1;
				if (($colonPosition = rindex($textToMarkUp, '::')) > 0)
					{
					$midPos += $colonPosition + 2;
					$textToMarkUp = substr($textToMarkUp, $colonPosition + 2);
					# Look for >name1::name2::name3</a>, trim to >name3</a>
					$mid =~ m!::([\w]+)</a>!;
					my $finalName = $1;
					$mid =~ s!>[\w:]+</a>!/>$finalName</a>!;
					}
				my $nextLinkPos = @$linksA;
				$linksA->[$nextLinkPos]{'lineNumInText'} = $currentLineNumber;
				$linksA->[$nextLinkPos]{'columnInText'}  = $midPos;
				$linksA->[$nextLinkPos]{'textToMarkUp'}  = $textToMarkUp;
				$linksA->[$nextLinkPos]{'linkType'}      = $linkType;
				$linksA->[$nextLinkPos]{'linkPath'}      = $mid;
				}
			}

		}
}
}    ##### AutoLink

{ ##### HTML tag, quote, and mark positions.
my @htmlTagStartPos;
my @htmlTagEndPos;
my $numHtmlTags;
my @quotePos;
my $numQuotes;
my %badQuotePosition;

my @markStartPos;
my @markLength;
my @isMarkStart;    # <mark...> gets 1, </mark> gets 0.

sub GetTagAndQuotePositions {
	my ($line) = @_;

	@htmlTagStartPos  = ();
	@htmlTagEndPos    = ();
	@quotePos         = ();
	%badQuotePosition = ();

	GetHtmlStartsAndEnds($line);
	$numHtmlTags = @htmlTagStartPos;

	GetQuotePositions($line);
	$numQuotes = @quotePos;

	# Identify "bad" quote positions, the ones inside HTML tags.
	GetBadQuotePositions();

	# Find starts and length of <mark...> and </mark>.
	GetMarkStartsAndLengths($line);
}

# Find start and end positions of HTML start/end tags on line.
sub GetHtmlStartsAndEnds {
	my ($line) = @_;

	while ($line =~ m!(<.+?>)!g)
		{
		my $startPos = $-[1];        # beginning of match
		my $endPos   = $+[1] - 1;    # one past last matching character without the -1
		push @htmlTagStartPos, $startPos;
		push @htmlTagEndPos,   $endPos;
		}
}

sub GetQuotePositions {
	my ($line) = @_;

	while ($line =~ m!(")!g)
		{
		my $startPos = $-[1];        # beginning of match
		push @quotePos, $startPos;
		}
}

# Identify "bad" quote positions, the ones inside HTML tags.
sub GetBadQuotePositions {

	for (my $i = 0 ; $i < $numQuotes ; ++$i)
		{
		my $isBadPos = 0;
		my $quotePos = $quotePos[$i];
		for (my $j = 0 ; $j < $numHtmlTags ; ++$j)
			{
			if ($quotePos >= $htmlTagStartPos[$j] && $quotePos <= $htmlTagEndPos[$j])
				{
				$isBadPos = 1;
				last;
				}
			}

		if ($isBadPos)
			{
			$badQuotePosition{$quotePos} = 1;
			}
		}
}

sub NextGoodQuotePosition {
	my ($badPos) = @_;
	my $nextGoodPos = -1;

	for (my $i = 0 ; $i < $numQuotes ; ++$i)
		{
		if ($badPos < $quotePos[$i] && !defined($badQuotePosition{$quotePos[$i]}))
			{
			$nextGoodPos = $quotePos[$i];
			last;
			}
		}
	return ($nextGoodPos);
}

sub IsBadQuotePosition {
	my ($pos) = @_;
	my $result = defined($badQuotePosition{$pos}) ? 1 : 0;
	return ($result);
}

sub InsideHtmlTag {
	my ($pos) = @_;
	my $result = 0;

	for (my $j = 0 ; $j < $numHtmlTags ; ++$j)
		{
		if ($pos >= $htmlTagStartPos[$j] && $pos <= $htmlTagEndPos[$j])
			{
			$result = 1;
			last;
			}
		}

	return ($result);
}

# Find starts and length of <mark...> and </mark>,
# and whether it's a start or end tag.
sub GetMarkStartsAndLengths {
	my ($line) = @_;

	@markStartPos = ();
	@markLength   = ();
	@isMarkStart  = ();

	while ($line =~ m!(</?mark[^>]*>)!g)
		{
		my $startPos = $-[1];    # beginning of match
		my $endPos   = $+[1];    # one past last matching character
		push @markStartPos, $startPos;
		push @markLength,   $endPos - $startPos;
		my $markStr       = $1;
		my $isMarkStarter = 1;
		if (index($markStr, '</') == 0)
			{
			$isMarkStarter = 0;
			}
		push @isMarkStart, $isMarkStarter;
		}
}

# Correct for missing <mark...> and </mark>
# as found in @markStartPos /@ markLength.
sub CorrectedPositionAndLength {
	my ($startPos, $repLength) = @_;
	my $correctedStartPos = $startPos;
	my $originalEndPos    = $startPos + $repLength;

	# Correct the start position by adding back lengths of
	# preceding marks.
	# And add back lengths of removed <mark> tags that were originally
	# in the stripped text.
	# We have to correct the position of each mark by removing
	# length of all preceding marks before comparing with the
	# (already stripped) $startPos and $originalEndPos.
	for (my $i = 0 ; $i < @markStartPos ; ++$i)
		{
		my $deflatedPosition = $markStartPos[$i];
		if ($i > 0)
			{
			my $pi = $i - 1;
			while ($pi >= 0)
				{
				$deflatedPosition -= $markLength[$pi];
				--$pi;
				}
			}

		if ($deflatedPosition < $startPos)
			{
			$correctedStartPos += $markLength[$i];
			}

		if ($deflatedPosition >= $startPos && $deflatedPosition <= $originalEndPos)
			{
			if ($deflatedPosition < $originalEndPos || !$isMarkStart[$i])
				{
				$repLength += $markLength[$i];
				}
			}
		}

	return ($correctedStartPos, $repLength);
}

# Valid after calling GetTagAndQuotePositions() above.
sub LineHasMarkTags {
	my $numTags = @markStartPos;
	my $result  = ($numTags > 0);
	return ($result);
}
}    ##### HTML tag, quote, and mark positions.

# Get links (except internal headers) for a range of lines in a CodeMirror view.
# Called by CmGetLinksForText().
sub AddWebAndFileLinksToVisibleLinesForCodeMirror {
	my (
		$text, $firstLineNum,   $path,         $linksA, $host,
		$port, $clientIsRemote, $allowEditing, $checkSpelling
	) = @_;
	$checkSpelling ||= 0;
	my @lines = split(/\n/, $text);

	my $dir = DirectoryFromPathTS($path);

	my $contextDir = DirectoryFromPathTS($path);

	my $restrictLinks = IsStandaloneTextFile($path, $contextDir);

	my ($baseName, $ext) = FileNameProperAndExtensionFromFileName($path);
	$ext = lc($ext);
	my $isText = IsTextFileExtension($ext);

	if (IsPerlExtension($ext))
		{
		for (my $counter = 0 ; $counter < @lines ; ++$counter)
			{
			my $currentLineNumber = $firstLineNum + $counter;
			if ($lines[$counter] =~ m!(use|import)\s+!)
				{
				AddModuleLinkToPerlForCodeMirror($lines[$counter],
					$dir, $host, $port, $clientIsRemote, $AllowLocalEditing, $currentLineNumber,
					$linksA);
				}
			}
		}

	for (my $counter = 0 ; $counter < @lines ; ++$counter)
		{
		my $currentLineNumber = $firstLineNum + $counter;
		AddWebAndFileLinksToLine(
			$lines[$counter],   $contextDir,   $host, $port,
			$clientIsRemote,    $allowEditing, '0',   $restrictLinks,
			$currentLineNumber, $linksA
		);

		AddGlossaryHints($lines[$counter], $path, $host, $port, $VIEWERNAME, 0, $currentLineNumber,
			$linksA);

		if ($checkSpelling && $isText)
			{
			SpellCheck($lines[$counter], $currentLineNumber, $linksA);
			}
		}
}

# Get links, for non-CodeMirror (txt pl etc) files.
sub AddWebAndFileLinksToVisibleLines {
	my (
		$text,           $path,         $ext,          $serverAddr, $server_port,
		$clientIsRemote, $allowEditing, $shouldInline, $inPopup,    $resultR
	) = @_;
	my @lines = split(/\n/, $text);

	my $dir = DirectoryFromPathTS($path);

	# If there's a glossary.txt file in the folder holding $path, at the same level,
	# then it's likely intended for conversion to HTML using gloss2html.pl: in
	# this case, links are restricted to the containing folder, and glossary popups
	# are taken from the glossary.txt file instead of glossary_master.txt files.
	my $restrictLinks = IsStandaloneTextFile($path, $dir);

	if (IsTextFileExtension($ext) || IsPodExtension($ext))
		{
		if (!$restrictLinks)
			{
			for (my $counter = 0 ; $counter < @lines ; ++$counter)
				{
				AddModuleLinkToText(\${lines [$counter]},
					$dir, $serverAddr, $server_port, $clientIsRemote, $allowEditing);
				}
			}
		}
	elsif (IsPerlExtension($ext))
		{
		# This is dead code for the moment, Perl is now displayed using CodeMirror.
		# Left in because you never know.
		for (my $counter = 0 ; $counter < @lines ; ++$counter)
			{
			if ($lines[$counter] =~ m!(use|import)\s*</span>!)
				{
				AddModuleLinkToPerl(\${lines [$counter]},
					$dir, $serverAddr, $server_port, $clientIsRemote, $AllowLocalEditing);
				}
			}
		}

	for (my $counter = 0 ; $counter < @lines ; ++$counter)
		{
		# TEST ONLY
		#print("$counter A\n");
		AddWebAndFileLinksToLine(\${lines [$counter]},
			$dir, $serverAddr, $server_port,
			$clientIsRemote, $allowEditing, $shouldInline, $restrictLinks);
		# TEST ONLY
		#print("$counter G\n");

		my $didSups = PreserveSups(\${lines [$counter]});
		AddGlossaryHints(\${lines [$counter]},
			$path, $serverAddr, $server_port, $VIEWERNAME, $inPopup);
		if ($didSups)
			{
			RestoreSups(\${lines [$counter]});
			}
		# TEST ONLY
		#print("$counter d.\n");
		}

	#$$resultR = join("\n", @lines);
	$$resultR = encode_utf8(join("\n", @lines));
}

{ ##### Check directory has a glossary.txt file.
# $DirHasGlossary{$dir} == 1 if $dir has been checked and has a glossary.txt file,
# else 0 if checked and no glossary, undef if dir not checked.
# Only for .txt files at the moment.
my %DirHasGlossary;

# Requires: $dir has a trailing forward slash.
sub IsStandaloneTextFile {
	my ($path, $dir) = @_;
	my $result = 0;
	if ($path =~ m!\.txt$!i)
		{
		if (!defined($DirHasGlossary{$dir}))
			{
			CheckDirHasGlossary($dir);
			}
		$result = $DirHasGlossary{$dir};
		}

	return ($result);
}

sub CheckDirHasGlossary {
	my ($dir) = @_;

	my $hasGlossary  = 0;
	my $glossaryPath = $dir . "glossary.txt";
	if (FileOrDirExistsWide($glossaryPath) == 1)
		{
		$hasGlossary = 1;
		}

	$DirHasGlossary{$dir} = $hasGlossary;
}

sub ForgetDirChecked {
	my ($dir) = @_;
	delete($DirHasGlossary{$dir});
}
}    ##### Check directory has a glossary.txt file.

sub WebLink {
	my ($url, $host, $port, $linkName) = @_;    # $linkName is optional, == $url if not supplied.
	$linkName ||= $url;
	my $result = "<a href='$url' target='_blank'>$linkName</a>";
	return ($result);
}

# ext.pm#313 $popularExtensionsForLanguage{'Plain Text'} = 'txt,text,conf,def,list,log';
# We just do txt, log, bat for linking.
sub IsTextFileExtension {
	my ($ext) = @_;
	return ($ext eq ".txt" || $ext eq ".log" || $ext eq ".bat");
	#return($ext =~ m!\.(txt|log|bat)$!);
}

# ext.pm#239 $extensionsForLanguage{'Perl Pod'} = 'pod';
sub IsPodExtension {
	my ($ext) = @_;
	return ($ext eq ".pod");
	#return($ext =~ m!^\.pod$!);
}

# ext.pm#312 $popularExtensionsForLanguage{'Perl'} = 'pl,pm,cgi,t,pod';
# (pod is treated separately.)
sub IsPerlExtension {
	my ($ext) = @_;
	return ($ext eq ".pl" || $ext eq ".pm" || $ext eq ".cgi" || $ext eq ".t");
	#return($ext =~ m!\.(p[lm]|cgi|t)$!);
}

# Turn 'use Package::Module;' into a link to cpan. One wrinkle, if it's a local-only module
# then link directly to the module. (This relies on user having indexed the module while
# setting up full text search, but I can't think of a better way.)
sub AddModuleLinkToText {
	my ($txtR, $dir, $host, $port, $clientIsRemote, $allowEditing) = @_;

	# Worth looking only if "use " or "import " appears in the text.
	if (index($$txtR, "use ") < 0 && index($$txtR, "import ") < 0)
		{
		return;
		}

	# Make a version of $$txtR with <mark> tags removed, remember where they are.
	GetMarkStartsAndLengths($$txtR);
	my $hasMarks     = LineHasMarkTags();
	my $strippedline = $$txtR;
	if ($hasMarks)
		{
		$strippedline =~ s!(</?mark[^>]*>)!!g;
		}


	# Collect replacement string for the module links, apply them in reverse at the end.
	my @reps;
	my @repsPositions;
	my @repLength;
	my $foundAModule = 0;

	# Look for use X::Y, import X::Y, use local_module etc. Some spurious matches
	# are happening in text files, but not I hope too many.
	while ($strippedline =~
m!^((\s*(use|import)\s+)(\w[0-9A-Za-z_:]+)(;| \"| qw| \'))|((.+?(use|import)\s+)([a-zA-Z][0-9A-Za-z_:]+)(;| \"| qw| \'))!g
		)
		#	while ($strippedline =~ m!^((\s*(use|import)\s+)(\w[0-9A-Za-z_:]+);)|((.+?(use|import)\s+)([a-zA-Z][0-9A-Za-z_:]+);)!g)
		{
		my $mid;
		my $midPos;
		my $midLength;
		if (defined($4))
			{
			$mid       = $4;                # the full module name eg "This", or "This::That"
			$midPos    = $-[4];
			$midLength = $+[4] - $midPos;
			}
		else
			{
			$mid       = $9;                # the full module name eg "This", or "This::That"
			$midPos    = $-[9];
			$midLength = $+[9] - $midPos;
			}

		# Avoid doing a single colon, such as use C:/folder. Also skip if an apostrophe
		# follows the $mid module name.
		if (   !(index($mid, ":") > 0 && index($mid, "::") < 0)
			&& !(substr($strippedline, $midPos + $midLength, 1) eq "'"))
			{
			# Get original text for $mid, with <mark> tags included.
			($midPos, $midLength) = CorrectedPositionAndLength($midPos, $midLength);
			my $displayMid = substr($$txtR, $midPos, $midLength);

			$mid =
				ModuleLink($mid, $displayMid, $dir, $host, $port, $clientIsRemote, $allowEditing);
			#$textCopy = substr($$txtR, 0, $midPos) . $mid . substr($$txtR, $midPos + $midLength);
			push @reps,          $mid;
			push @repsPositions, $midPos;
			push @repLength,     $midLength;
			$foundAModule = 1;
			}
		}

	# Apply replacements to $$txtR in reverse order to preserve positions.
	my $numReps = @reps;
	if ($numReps)
		{
		for (my $i = $numReps - 1 ; $i >= 0 ; --$i)
			{
			$$txtR =
				  substr($$txtR, 0, $repsPositions[$i])
				. $reps[$i]
				. substr($$txtR, $repsPositions[$i] + $repLength[$i]);
			}
		}
}

# NOT USED at the moment: Perl is now displayed in the Viewer using CodeMirror.
# See AddModuleLinkToPerlForCodeMirror() just above.
# Turn 'use Package::Module;' into a link to cpan. One wrinkle, if it's a local-only module
# then link directly to the module. (This relies on user having indexed the module while
# setting up full text search, but I can't think of a better way.)
# Another wrinkle, if see "use base qw(Top::Next);" then try to link to /Top/Next.pm.
# Typical "use" with qw: "use base           qw(Text::Markdown);" is seen as
# <span class="Keyword">use</span> <span class="Package">
# base</span>           <span class="Quote">qw(</span><span class="String">Text::Markdown</span>
# <span class="Quote">)</span><span class="Symbol">;</span>
# TODO this picks up the occasional spurious "use" mention, though not very often.
sub AddModuleLinkToPerl {
	my ($txtR, $dir, $host, $port, $clientIsRemote, $allowEditing) = @_;

	# Worth looking only if "use" appears in the text.
	if (index($$txtR, "use") < 0)
		{
		return;
		}

	# Make a version of $$txtR with <mark> tags removed, remember where they are.
	GetMarkStartsAndLengths($$txtR);
	my $hasMarks     = LineHasMarkTags();
	my $strippedline = $$txtR;
	if ($hasMarks)
		{
		$strippedline =~ s!(</?mark[^>]*>)!!g;
		}

	my $modulePartialPath   = '';
	my $displayedModuleName = '';
	my $dispPosition;
	my $dispLength;
	my $pre  = '';
	my $post = '';

	if ($strippedline =~
m!^(.*?use\s*</span>\s*<span class=['"]Package['"]>)(base\s*)(</span>\s*<span class=['"]Quote['"]>qw\(</span><span class=['"]String['"]>)([^<]+)(</span><span class=['"]Quote['"]>\)</span><span class=['"]Symbol['"]>;</span>.*?)$!
		)
		{
		$pre = $1;
		my $base         = $2;
		my $intermediate = $3;
		$modulePartialPath   = $4;
		$post                = $5;
		$displayedModuleName = $base;
		$dispPosition        = $-[2];
		$dispLength          = $+[2] - $dispPosition;

		$post = $intermediate . $modulePartialPath . $post;
		}

	elsif (
		$strippedline =~ m!^(.*?use\s*</span>\s*<span class=['"]Package['"]>)([^<]+)(</span>.*?)$!
		|| $$txtR =~ m!(.*?import\s*</span>\s*<span class=['"]Bareword['"]>)([^<]+)(</span>.*?)$!)
		{
		$pre                 = $1;
		$modulePartialPath   = $2;
		$post                = $3;
		$displayedModuleName = $modulePartialPath;
		$dispPosition        = $-[2];
		$dispLength          = $+[2] - $dispPosition;
		}

	if ($pre ne '')
		{
		($dispPosition, $dispLength) = CorrectedPositionAndLength($dispPosition, $dispLength);
		$displayedModuleName = substr($$txtR, $dispPosition, $dispLength);
		my $mid = ModuleLink($modulePartialPath, $displayedModuleName, $dir, $host, $port,
			$clientIsRemote, $allowEditing);
		$$txtR =
			substr($$txtR, 0, $dispPosition) . $mid . substr($$txtR, $dispPosition + $dispLength);
		}
}

# Return links to metacpan and to source for a Perl module mention.
sub ModuleLink {
	my ($srcTxt, $displayText, $dir, $host, $port, $clientIsRemote, $allowEditing, $linkTypeR) = @_;
	my $result = '';

	my $isCustom          = 0;
	my $modulePartialPath = $srcTxt . '.pm';
	if (index($srcTxt, '::') > 0)
		{
		$modulePartialPath =~ s!::!/!g;
		}

	my $fullPath = FullPathInContextTrimmed($modulePartialPath, $dir)
		;    # reverse_filepaths.pm#FullPathInContextTrimmed()
	if ($fullPath ne '')
		{
		if ($fullPath !~ m!/perl(64)?/!i)
			{
			$isCustom = 1;
			}
		}

	if ($isCustom)
		{
		# Link to file, follow with edit link.
		my $editLink = '';
		if ($allowEditing)
			{
			$$linkTypeR = 'perlModuleCustomEditable';
			$editLink =
				  " <a href='' class='canedit' onclick=\"editOpen('$fullPath'); return false;\">"
				. "<img src='edit1.png' width='17' height='12' />" . '</a>';
			}
		else
			{
			$$linkTypeR = 'perlModuleCustomNoEdit';
			}
		my $viewerLink =
"<a href=\"http://$host:$port/$VIEWERNAME/?href=$fullPath\" onclick=\"openView(this.href, '$VIEWERNAME'); return false;\"  target=\"_blank\">$displayText</a>";
		$result = "$viewerLink$editLink";
		}
	else    # path not found, or path found but in main Perl or Perl64 folder
		{
		#
		my $docsLink = "<a href='https://metacpan.org/pod/$srcTxt' target='_blank'></a>";

		# Link to file if possible, follow with meta-cpan link.
		if ($fullPath ne '')
			{
			$$linkTypeR = 'perlModuleHaveCpan';
			my $viewerLink =
"<a href=\"http://$host:$port/$VIEWERNAME/?href=$fullPath\" onclick=\"openView(this.href, '$VIEWERNAME'); return false;\"  target=\"_blank\">$displayText</a>";
			$result = "$viewerLink$docsLink";
			}
		else    # just tack on a meta-cpan link - but ONLY if module name starts with [A-Z].
			{
			my $firstChar = substr($srcTxt, 0, 1);
			my $ordVal    = ord($firstChar);
			if ($ordVal >= 65 && $ordVal <= 90)
				{
				$$linkTypeR = 'perlModuleOnlyCpan';
				$result     = $displayText . $docsLink;
				}
			else
				{
				$$linkTypeR = 'perlModuleNoLinks';
				$result     = $displayText;
				}
			}
		}

	return ($result);
}

# Return HTML link for a link mention in a Pod file.
sub PodLink {
	my ($srcTxt, $dir, $host, $port, $clientIsRemote, $allowEditing) = @_;
	my $result = '';

	# Separate displayed text from name.
	my $text;
	my $name;
	my $pos;
	if (($pos = index($srcTxt, '|')) > 0)
		{
		$text = substr($srcTxt, 0, $pos);
		$name = substr($srcTxt, $pos + 1);
		}
	else
		{
		$text = $srcTxt;
		$name = $srcTxt;
		}

	# Is it one of them hyperlink things?
	if (index($name, 'http') == 0)
		{
		#$result = WebLink($name, $host, $port, $text);
		}
	else
		{
		# Tweak, for something like "See Bit::Vector::Overload(3)" strip the (3).
		$name =~ s!\s*\(\d+\)\s*$!!;
		$result = ModuleLink($name, $text, $dir, $host, $port, $clientIsRemote, $allowEditing);
		}

	return ($result);
}

sub AddToDictionary {
	my ($obj, $formH, $peeraddress) = @_;
	my $word = (defined($formH->{'word'})) ? $formH->{'word'} : '';
	if ($word eq '')
		{
		return ("nope");
		}

	my $result = "yes";
	my $res    = AddOneWordToDictionary($word);    #intramine_spellcheck.pm
	if (!$res)
		{
		$result = "nope";
		}

	return ($result);
}

# Currently $lastLineNum is ignored, and $$resultR is set to
# changed lines for any "hunk" from git containing $firstLineNum.
sub CmGetChangedLineListForText {
	my ($path, $firstLineNum, $lastLineNum, $resultR) = @_;

	$path =~ s!\\!/!g;
	my $properPath = Win32::GetLongPathName($path);
	if (defined($properPath) && $properPath ne '')
		{
		$path = $properPath;
		}
	$path =~ s!\\!/!g;
	my $gitDir = GetGitDirectoryFromPath($path);
	if ($gitDir eq "")
		{
		$$resultR = " ";
		# TEST ONLY
		#print("NO GIT DIR for |$path|\n");
		return;
		}

	my $relativePath = substr($path, length($gitDir) + 1);
	chdir($gitDir);
	# TEST ONLY
	#print("\$gitDir: |$gitDir|\n");
	#print("\$relativePath: |$relativePath|\n");
	#print("First line num: |$firstLineNum|, last line num |$lastLineNum|\n");

	#my $gitCmd = "git diff HEAD --unified=0 -- \"$relativePath\" 2>NUL";
	my $gitCmd = "git diff HEAD -- \"$relativePath\" 2>NUL";

	# Call git for a list of differences between current saved version
	# and last committed version. Note git might not even be installed.
	my $diffs = `$gitCmd`;

	# TEST ONLY
	# if ($diffs eq '')
	# 	{
	# 	print("NO DIFFS.\n");
	# 	}
	# else
	# 	{
	# 	print("diffs: |$diffs|\n");
	# 	}

	if ($diffs ne '')
		{
		$$resultR = '';
		my @changedLines;    # The text, in an array 0..up
		my @lineNumbers;     # Line number for the changed lines, negative means delete
		GetChangedLinesForRange($diffs, $firstLineNum, $lastLineNum, \@changedLines, \@lineNumbers);
		# Package up as HTML.
		my $numChangedLines = @changedLines;
		for (my $i = 0 ; $i < $numChangedLines ; ++$i)
			{
			my $lineWithType = $lineNumbers[$i];
			my $lineType     = substr($lineWithType, 0, 1);
			my $lineNumber   = substr($lineWithType, 1);
			my $line         = $changedLines[$i];

			my $plusMinusAtLineStart = '';
			if ($line =~ m!^([+-])!)
				{
				$plusMinusAtLineStart = $1;
				$line =~ s!^[+-]!!;
				}
			$plusMinusAtLineStart = &HTML::Entities::encode($plusMinusAtLineStart);

			$line =~ s!%!%25!g;
			$line =~ s!\+!%2B!g;

			# This decode is critical for non_ASCII, and was a real b*gger to discover.
			$line = decode_utf8($line);
			# And the HTML if any on the line needs to be "denatured".
			$line = &HTML::Entities::encode($line);

			# Preserve tabs and spaces. Except single spaces, those are needed for word-wrap.
			# Since generating a matching number of non-breaking spaces is hard, we will fudge
			# an approach that handles up to 8 consecutive spaces, and avoids single spaces.
			$line =~ s!        !&nbsp; &nbsp; &nbsp; &nbsp; !g;    # 8
			$line =~ s!       !&nbsp; &nbsp; &nbsp; &nbsp;!g;      # 7
			$line =~ s!      !&nbsp; &nbsp; &nbsp; !g;             # 6
			$line =~ s!     !&nbsp; &nbsp; &nbsp;!g;               # 5
			$line =~ s!    !&nbsp; &nbsp; !g;                      # 4
			$line =~ s!   !&nbsp; &nbsp;!g;                        # 3
			$line =~ s!  !&nbsp; !g;                               # 2
			$line =~ s!\t!&nbsp;&nbsp;&nbsp;&nbsp;!g;              # tabs -> 4 nbsp

			my $lineClass = '';
			if ($lineType eq 'N')
				{
				$lineClass = ' pos_line_class';
				}
			elsif ($lineType eq 'D')
				{
				$lineClass = ' neg_line_class';
				}

			my $spacer = '   ';
			# my $spacer = '';
			# if ($lineNumber < 10)
			# 	{
			# 	$spacer = '   ';
			# 	}
			# elsif ($lineNumber < 100)
			# 	{
			# 	$spacer = '  ';
			# 	}
			# elsif ($lineNumber < 1000)
			# 	{
			# 	$spacer = ' ';
			# 	}

			# $lineNumber is nSNONE or NONESn or nSn where n is an integer. Eg NONES72, 72SNONE.
			my $leftNum      = ' ';
			my $rightNum     = ' ';
			my $nonePosition = index($lineNumber, 'NONE');
			if ($nonePosition >= 0)
				{
				if ($nonePosition == 0)
					{
					my $separatorPos = index($lineNumber, 'S');
					$rightNum = substr($lineNumber, $separatorPos + 1);
					}
				else
					{
					my $separatorPos = index($lineNumber, 'S');
					$leftNum = substr($lineNumber, 0, $separatorPos);
					}
				}
			else
				{
				my $separatorPos = index($lineNumber, 'S');
				$leftNum  = substr($lineNumber, 0, $separatorPos);
				$rightNum = substr($lineNumber, $separatorPos + 1);
				}

			my $finalLine =
"<tr class='diffrow$lineClass'><td>$leftNum</td><td>$rightNum</td><td>$plusMinusAtLineStart</td><td>$line</td></tr>\n";
			# 			my $finalLine =
			# "<tr class='diffrow$lineClass'><td n='$lineNumber$spacer$plusMinusAtLineStart'></td><td class='diff_line_num'>$line</td></tr>\n";
			if ($$resultR eq '')
				{
				$$resultR = "<div id='diffTableId'><table id='thisisthetablefordiffdetails'>\n";
				}

			$$resultR .= $finalLine;
			#$$resultR .=
			#	"<p class='$lineClass'><span class='diff_line_num'>$lineNumber</span>$line</p>";
			}

		if ($$resultR ne '')
			{
			$$resultR .= "</table></div>\n";
			}

		$$resultR = encode_utf8($$resultR);
		}
	else
		{
		$$resultR = "nope";
		}

	if ($$resultR eq '')
		{
		$$resultR = "nope";
		}
}

sub CmSpecificGitDiffs {
	my ($obj, $formH, $peeraddress) = @_;
	my $result = 'nope';

	if (   defined($formH->{'path'})
		&& defined($formH->{'first'})
		&& defined($formH->{'last'}))
		{
		my $path         = $formH->{'path'};
		my $firstLineNum = $formH->{'first'};
		my $lastLineNum  = $formH->{'last'};
		CmGetChangedLineListForText($path, $firstLineNum, $lastLineNum, \$result);
		}

	return ($result);
}

sub CmGetSpecifChangesForText {
	my ($path, $firstLineNum, $lastLineNum, $resultR) = @_;
	$path =~ s!\\!/!g;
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

	my $gitCmd = "git diff HEAD --unified=0 -- \"$relativePath\" 2>NUL";
	#my $gitCmd = "git diff HEAD -- \"$relativePath\" 2>NUL";

	# Call git for a list of differences between current saved version
	# and last committed version. Note git might not even be installed.
	my $diffs = `$gitCmd`;
	if ($diffs ne '')
		{
		my @changedLineNumbers;
		GetLineNumbersForChangedLines($diffs, \@changedLineNumbers);
		my $numLineNumbers = @changedLineNumbers;
		if ($numLineNumbers)
			{
			my @visibleLineNumbers;
			for (my $i = 0 ; $i < $numLineNumbers ; ++$i)
				{
				push @visibleLineNumbers, $changedLineNumbers[$i];
				}

			my $numVisibleNumbers = @visibleLineNumbers;
			if ($numVisibleNumbers > 0)
				{
				# TEST ONLY
				#print("Diffs: |@visibleLineNumbers|\n");
				my %arrHash;
				$arrHash{'arr'} = \@visibleLineNumbers;
				my $json = \%arrHash;
				#####$$resultR = uri_escape_utf8(encode_json($json));
				$$resultR = encode_json($json);
				}
			}
		}
}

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

# An extra character is added to the start of the line number:
# N: new/changed
# D: deleted
# C: context
# Revised, context lines are not included in $diffs due to --unified=0 in the git call.
sub xGetLineNumbersForChangedLines {
	my ($diffs, $changedLineNumsArr) = @_;
	my @lines = split(/\n/, $diffs);

	# TEST ONLY
	WriteTextFileWide("C:/perlprogs/IntraMine/temp/diffs.txt", $diffs);
	# print("--------------\n");
	# for (my $i = 0 ; $i < @lines ; ++$i)
	# 	{
	# 	print("$lines[$i]\n");
	# 	}
	# print("--------------\n");

	my $atatLineStart       = -1;
	my $plusSeen            = 0;
	my $negSeen             = 0;
	my $negLine             = 0;
	my $consecutiveNegCount = 0;
	my $numLines            = @lines;
	my $line                = '';

	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		my $line = $lines[$i];
		# Eg @@ -27,7 +27,7 @@...
		# or @@ -665,8 +668,15
		if (index($line, '@@') == 0
			&& ($line =~ m!^@@\s+\-\d+,\d+\s+\+(\d+),(\d+)! || $line =~ m!^@@\s+\-\d+\s+\+(\d+)!))
			{
			# Push any neg line if saw neg but no positive.
			if ($negSeen && !$plusSeen)
				{
				push @$changedLineNumsArr, 'D' . $negLine;
				}
			$plusSeen      = 0;
			$negSeen       = 0;
			$negLine       = 0;
			$atatLineStart = $1 - 1;
			}
		elsif ($atatLineStart > 0)
			{
			++$atatLineStart;
			if (index($line, '+') == 0)
				{
				if ($consecutiveNegCount)
					{
					$atatLineStart -= $consecutiveNegCount;
					}
				$plusSeen = 1;
				push @$changedLineNumsArr, 'N' . $atatLineStart;
				$consecutiveNegCount = 0;
				}
			elsif (index($line, '-') == 0)
				{
				++$consecutiveNegCount;
				$negSeen = 1;
				$negLine = $atatLineStart;
				#--$atatLineStart;
				}
			else    # "Context" line, no + or - at start
				{
				if ($consecutiveNegCount)
					{
					$atatLineStart -= $consecutiveNegCount;
					}
				push @$changedLineNumsArr, 'C' . $atatLineStart;
				$consecutiveNegCount = 0;
				}
			}
		}

	if ($negSeen && !$plusSeen)
		{
		push @$changedLineNumsArr, 'D' . $negLine;
		}


	#print("Changed:\n");
	#print("@$changedLineNumsArr\n");
}

# Fill $changedLineNumsArr with line numbers, 1 based.
# These are used to place gutter markers down the left side of the text,
# and put scroll bar markers over on the right.
# An extra character is added to the start of the line number:
# N: new/changed
# D: deleted
# C: context
# Revised, context lines are not included in $diffs thanks to --unified=0 in the git call.
sub GetLineNumbersForChangedLines {
	my ($diffs, $changedLineNumsArr) = @_;
	my @lines    = split(/\n/, $diffs);
	my $numLines = @lines;

	# TEST ONLY
	WriteTextFileWide("C:/perlprogs/IntraMine/temp/diffdump3.txt", $diffs);

	my $atatLineStart         = -1;
	my $previousAtatLineStart = -1;
	#my $left = -1;
	my $right                  = -1;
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
			#$left = $1;
			$right = $2;
			if ($right == 0)
				{
				$right = 1;
				}
			$atatLineStart = $right;
			$plusSeen      = 0;
			$negSeen       = 0;

			# if ($negSeen && !$plusSeen && $previousAtatLineStart > 0)
			# 	{
			# 	push @$changedLineNumsArr, 'D' . $previousAtatLineStart;
			# 	}
			$previousAtatLineStart = $atatLineStart;
			}
		elsif ($atatLineStart >= 0)
			{
			if (index($line, '+') == 0)
				{
				push @$changedLineNumsArr, 'N' . $right;
				$plusSeen = 1;
				++$right;
				}
			elsif (index($line, '-') == 0)
				{
				if ($lastDeleteNumberPushed != $right)
					{
					push @$changedLineNumsArr, 'D' . $right;
					}
				$lastDeleteNumberPushed = $right;
				$negSeen                = 1;
				#++$left;
				}
			# no else - there are no context lines here
			}
		}

	# if ($negSeen && !$plusSeen && $previousAtatLineStart > 0)
	# 	{
	# 	push @$changedLineNumsArr, 'D' . $previousAtatLineStart;
	# 	}
}

# firstLineNum is the line of interest: capture the chunk of changes
# containing it.
# An extra character is added to the start of the line number:
# N: new/changed
# D: deleted
# C: context
sub xGetChangedLinesForRange {
	my ($diffs, $firstLineNum, $lastLineNum, $changedLinesArr, $lineNumbersArr) = @_;
	my @lines               = split(/\n/, $diffs);
	my $numLines            = @lines;
	my $atatLineStart       = -1;
	my $lastLineNumInChunk  = -1;
	my $inTheRightChunk     = 0;
	my $wantedChunkSeen     = 0;
	my $consecutiveNegCount = 0;

	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		my $line = $lines[$i];
		# Eg @@ -27,7 +27,7 @@...
		# or @@ -665,8 +668,15
		# or @@ -24 +23,0 @@
		if (index($line, '@@') == 0
			&& ($line =~ m!^@@\s+\-\d+,\d+\s+\+(\d+),(\d+)! || $line =~ m!^@@\s+\-\d+\s+\+(\d+)!))
			{
			$atatLineStart = $1 - 1;
			if (defined($2))
				{
				$lastLineNumInChunk = $atatLineStart + $2;
				}
			else
				{
				$lastLineNumInChunk = $atatLineStart + 1;
				}

			# TEST ONLY
			# 			print(
			# "\$firstLineNum $firstLineNum, \$atatLineStart $atatLineStart, \$lastLineNumInChunk $lastLineNumInChunk\n"
			# 			);

			if ($firstLineNum >= $atatLineStart && $firstLineNum <= $lastLineNumInChunk)
				{
				$inTheRightChunk = 1;
				$wantedChunkSeen = 1;
				}
			else
				{
				$inTheRightChunk = 0;
				}
			}
		else
			{
			if ($inTheRightChunk)
				{
				++$atatLineStart;
				if (index($line, '+') == 0)
					{
					if ($consecutiveNegCount)
						{
						$atatLineStart -= $consecutiveNegCount;
						}
					#$plusSeen = 1;
					#push @$changedLineNumsArr, $atatLineStart;
					push @$changedLinesArr, $line;
					push @$lineNumbersArr,  'N' . $atatLineStart;
					$consecutiveNegCount = 0;
					}
				elsif (index($line, '-') == 0)
					{
					++$consecutiveNegCount;
					#$negSeen = 1;
					#$negLine = $atatLineStart;
					push @$changedLinesArr, $line;
					push @$lineNumbersArr,  'D' . $atatLineStart;
					}
				else    # "context" line, no + or -
					{
					if ($consecutiveNegCount)
						{
						$atatLineStart -= $consecutiveNegCount;
						}
					push @$changedLinesArr, $line;
					push @$lineNumbersArr,  'C' . $atatLineStart;
					$consecutiveNegCount = 0;
					}
				}
			elsif ($wantedChunkSeen)
				{
				last;
				}
			}
		}
}

sub GetChangedLinesForRange {
	my ($diffs, $firstLineNum, $lastLineNum, $changedLinesArr, $lineNumbersArr) = @_;
	my @lines    = split(/\n/, $diffs);
	my $numLines = @lines;

	my $atatLineStart           = -1;
	my $firstDiffLineNumInChunk = -1;
	my $lastDiffLineNumInChunk  = -1;
	my $previousAtatLineStart   = -1;
	my $left                    = -1;
	my $right                   = -1;
	my $plusSeen                = 0;
	my $negSeen                 = 0;
	my $inTheRightChunk         = 0;
	my $wantedChunkSeen         = 0;

	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		my $line = $lines[$i];

		if (
			index($line, '@@') == 0
			&& (   $line =~ m!^@@\s+\-(\d+),\d+\s+\+(\d+),(\d+)!
				|| $line =~ m!^@@\s+\-(\d+)\s+\+(\d+)!)
			)
			{
			$left  = $1;
			$right = $2;
			if (defined($3))
				{
				if ($right >= 4)
					{
					$firstDiffLineNumInChunk = $right + 3 - 1;
					$lastDiffLineNumInChunk  = $firstDiffLineNumInChunk + $3 - 6 + 1;
					}
				else
					{
					$firstDiffLineNumInChunk = $right;
					$lastDiffLineNumInChunk  = $firstDiffLineNumInChunk + $3;
					}
				}
			else
				{
				if ($right >= 4)
					{
					$firstDiffLineNumInChunk = $right + 3 - 1;
					}
				else
					{
					$firstDiffLineNumInChunk = $right;
					}
				$lastDiffLineNumInChunk = $firstDiffLineNumInChunk + 1 + 1;
				}

			if ($lastDiffLineNumInChunk < $firstDiffLineNumInChunk)
				{
				$lastDiffLineNumInChunk = $firstDiffLineNumInChunk;
				}
			if (   $firstLineNum >= $firstDiffLineNumInChunk
				&& $firstLineNum <= $lastDiffLineNumInChunk)
				{
				$atatLineStart   = $right;
				$plusSeen        = 0;
				$negSeen         = 0;
				$inTheRightChunk = 1;
				$wantedChunkSeen = 1;
				}
			else
				{
				$inTheRightChunk = 0;
				}

			# TEST ONLY
			# print("\@\@: |$line|\n");
			# TEST ONLY
			# 			print(
			# "\$firstDiffLineNumInChunk $firstDiffLineNumInChunk, \$atatLineStart $atatLineStart, \$lastDiffLineNumInChunk $lastDiffLineNumInChunk vs \$firstLineNum $firstLineNum\n"
			#			);

			}
		else
			{
			if ($inTheRightChunk)
				{
				if (index($line, '+') == 0)
					{
					push @$changedLinesArr, $line;
					my $lineNumEntry = 'N' . 'NONE' . 'S' . $right;
					push @$lineNumbersArr, $lineNumEntry;
					$plusSeen = 1;
					++$right;
					}
				elsif (index($line, '-') == 0)
					{
					push @$changedLinesArr, $line;
					my $lineNumEntry = 'D' . $left . 'S' . 'NONE';
					push @$lineNumbersArr, $lineNumEntry;
					$negSeen = 1;
					++$left;
					}
				else    # context line
					{
					push @$changedLinesArr, $line;
					my $lineNumEntry = 'C' . $left . 'S' . $right;
					push @$lineNumbersArr, $lineNumEntry;
					++$left;
					++$right;
					}
				}
			elsif ($wantedChunkSeen)
				{
				last;
				}
			}
		}
}

{ ##### Perl builtin links
my %builtinLinks;    # $builtinLinks{'chomp'} = 'https://perldoc.perl.org/functions/chomp';

sub InitPerlBuiltins {
	my ($filePath) = @_;

	%builtinLinks = ();

	my $links = ReadTextFileDecodedWide($filePath);
	if ($links eq '')
		{
		return;
		}
	my @lines = split(/\n/, $links);
	for (my $i = 0 ; $i < @lines ; ++$i)
		{
		if ($lines[$i] ne '')
			{
			my @keyLink = split(/\t/, $lines[$i]);
			$builtinLinks{$keyLink[0]} = $keyLink[1];
			}
		}
}

sub HasExtensionForPerlBuiltinLookup {
	my ($filePath) = @_;
	my $result = ($filePath =~ m!\.(pl|pm|cgi|t|pod|txt|text|conf|def|list|log)$!i);
	return ($result);
}

sub LinkForPerlBuiltin {
	my ($suspectBuiltinName) = @_;
	my $result = '';
	if (defined($builtinLinks{$suspectBuiltinName}))
		{
		$result = $builtinLinks{$suspectBuiltinName};
		}

	return ($result);
}
}    ##### Perl builtin links
