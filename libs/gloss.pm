# gloss.pm: a module for Gloss, IntraMine's minimal memorable Markdown variant for your intranet.
# This module is used by:
#  - intramine_todolist.pl
#  - intramine_glossary.pm
#  - gloss2html.pl
# And intramine_glossary.pm is used in intramine_linker.pl only.
# Full Gloss for text files is done in intramine_viewer.pl#GetPrettyTextContents().
# This is a slightly reduced version of Gloss:
# - linking: only web links and full paths in double quotes are supported
# - there is no automatic table of contents
# - line numbers are not supported
# - lesser niceties, such as highlighting all instances of a selection, are not supported.
# For usage, see Gloss.txt.

package gloss;
require Exporter;
use Exporter qw(import);

use strict;
use warnings;
#use Carp qw(cluck longmess shortmess); # when the going gets tough...
use utf8;
use MIME::Base64 qw(encode_base64);
use HTML::Entities;
use Path::Tiny qw(path);
use lib path($0)->absolute->parent->child('libs')->stringify;
use common;
use intramine_config;
use win_wide_filepaths;
use ext;
use Image::Size;

# A class to signal we are in a footnote body.
# See intramine_glossary.pm#EvaluateGlossaryCandidates() near the top.
my $FOOTNOTE_CLASS = ' class="XFOOTNOTEX"';

# Popup definition image cache.
my $ImageKeyBase;      # Typ '__img__cache__'
my $ImageCounter;      # Int 1..up index for popup definition images.
my %KeyForImagePath;   # $KeyForImagePath{'path/to/image.xxx'} = '__img__cache__00007';
my $ImageCache;        # holds JS for the imageCache Map decl and entries. Note NO <script> wrapper.

# These are set when Gloss() is called.
my $IMAGESDIR;
my $COMMONIMAGESDIR;
my $HashHeadingRequireBlankBefore;

# VS Code is messing with me, trying to work around it. Success!
my $CONFIGLOADED = 0;

BEGIN {
	$CONFIGLOADED = 0;
}

# Return an HTML version of $text with Gloss-style markdown.
# Note no table of contents here.
# Contents are put in a simple table without line numbers.
#
# For the call from gloss2html.pl, these are undef:
# $callbackFullPath, $callbackFullDirectoryPath.
sub Gloss {
	my (
		$text,                      $serverAddr,       $mainServerPort,
		$contentsR,                 $doEscaping,       $imagesDir,
		$commonImagesDir,           $contextDir,       $callbackFullPath,
		$callbackFullDirectoryPath, $doNotCacheImages, $thisIsInAFootnoteRaw,
		$crampedDisplay
	) = @_;
	$doNotCacheImages = defined($doNotCacheImages) ? $doNotCacheImages : 0;
	my $thisIsInAFootnote = defined($thisIsInAFootnoteRaw) ? $thisIsInAFootnoteRaw : 0;
	$crampedDisplay  = defined($crampedDisplay) ? $crampedDisplay : 0;
	$IMAGESDIR       = $imagesDir;
	$COMMONIMAGESDIR = $commonImagesDir;

	my $MaxBlockQuoteNumber = 5;    # max block quote indent level: see non_cm_text.css#br

	if (!defined($doEscaping))
		{
		$doEscaping = 1;
		}

	if ($doEscaping)
		{
		$text = horribleUnescape($text);
		}

	# Hover images instead of inlining them if "cramped display" (eg ToDo).
	my $inlineImages              = ($crampedDisplay) ? 0 : 1;
	my $shortenDisplayedLinkNames = ($crampedDisplay) ? 1 : 0;

	if (!$CONFIGLOADED)
		{
		LoadConfigValues();
		$CONFIGLOADED = 1;
		}

	# For ATX-style headings that start with a '#', optionally require blank line before
	# (which is the default).
	$HashHeadingRequireBlankBefore = CVal("HASH_HEADING_NEEDS_BLANK_BEFORE");

	# Put a special class for lines in a footnote body.
	my $footnoteBodyClass = ($thisIsInAFootnote) ? $FOOTNOTE_CLASS : '';

	my @lines = split(/\n/, $text);

	my @jumpList;
	my $lineNum = 1;
	my %sectionIdExists;           # used to avoid duplicated anchor id's for sections.
	my $orderedListNum     = 0;
	my $secondOrderListNum = 0;
	my $unorderedListDepth = 0;    # 0 1 2 for no list, top level, second level.
	my $justDidHeadingOrHr = 0;
	# We're in a table from a line that starts with TABLE|[_ \t:.-]? until a line with no tabs.
	# Or a "toothpick" table, with '|' in a header row and a delimiter row with at least one '|'.
	my $inATable            = 0;
	my $haveGlossTables     = 0;
	my $haveToothpickTables = 0;
	my $inACodeBlock        = 0;    # Set if see CODE on a line by itself,
									# continue until ENDCODE on a line by itself.
		# For ATX-style headings  eg "## heading", require a blank line before the heading line.
	my $lineIsBlank       = 1;
	my $lineBeforeIsBlank = 1;    # Initally there is no line before, so it's kinda blank:)

	my $numLines = @lines;

	# Block quote tracking.
	my @bqLineNumber;
	my @bqLevelClass;             # bq, bq1, bq2...
	my %bqLineIIsIndented;        # $bqLineIIsIndented{$i} with $i in the loop just below
	my $bqBaseClass = 'bq';
	# Block quote tracking, just for equations.
	# Strictly speaking a hash isn't needed, but there won't be many entries.
	my %equationBqLevelForI;    # $equationBqLevelForI{$i} = 0..max indent level

	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		# Pick up on block quote lines, starting with '>'. Remove the
		# block quote marker(s), remember nesting level for down below at the end.
		if (index($lines[$i], ">") >= 0 && $lines[$i] =~ m!^\s*>!)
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
			# Note below if we hit an equation start we skip $i ahead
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
				$bqLineIIsIndented{$i} = 1;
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
		if (!$inATable)
			{
			if (
				   $lines[$i] eq 'CODE'
				|| (!$inACodeBlock && $lines[$i] =~ m!^ {0,3}````*\s*[^`]*$!)
				|| (!$inACodeBlock && $lines[$i] =~ m!^ {0,3}~~~~?\s*[^~]*$!)
				|| (  !$inACodeBlock
					&& $lines[$i] =~ m!^ {0,3}~~~~~~*\s*[^~]*$!
					&& $lines[$i - 1] =~ m!^<tr><td></td></tr>!)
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

		# Code blocks, done with at least four leading spaces: do line by line
		# trimming four spaces.
		if ($inACodeBlock != 1)
			{
			if (index($lines[$i], '    ') == 0)
				{
				$lines[$i]    = substr($lines[$i], 4);
				$lines[$i]    = 'XSTARTCBX ' . $lines[$i] . 'XENDCBX';
				$inACodeBlock = 2;
				}
			elsif (index($lines[$i], "\t") == 0)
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

		AddEmphasis(\$lines[$i]);

		if (!$inATable)
			{
			UnorderedList(\$lines[$i], \$unorderedListDepth);
			OrderedList(\$lines[$i], \$orderedListNum, \$secondOrderListNum);

			# ATX-style headings eg "## heading".
			if ($lines[$i] =~ m!^ {0,3}#+\s+!
				&& ($lineBeforeIsBlank || !$HashHeadingRequireBlankBefore))
				{
				if ($i > 0)
					{
					Heading(\$lines[$i], \$lines[$i - 1], undef, \@jumpList, $i, \%sectionIdExists);
					}
				else    # first line
					{
					Heading(\$lines[$i], undef, undef, \@jumpList, $i, \%sectionIdExists);
					}
				$justDidHeadingOrHr = 1;
				}
			# Underlines -> hr or heading. Heading requires altering line before underline.
			elsif ($i > 0 && $lines[$i] =~ m!^ {0,3}[_\*=~-][_\*=~-]([_\*=~-]+)$!)
				{
				my $underline = $1;
				if (length($underline) <= 2)    # ie three or four total
					{
					# Pass 0 if $thisIsInAFootnote == 0 OR 2
					# (2 means in a footnote reference showhint popup)
					my $trueFootnote = 0;
					if (defined($thisIsInAFootnoteRaw))
						{
						$trueFootnote = $thisIsInAFootnoteRaw;
						if ($trueFootnote == 2)
							{
							$trueFootnote = 0;
							}
						}
					HorizontalRule(\$lines[$i], $lineNum, $trueFootnote);
					}
				elsif (
					$justDidHeadingOrHr == 0)   # a heading - put in anchor and add to jump list too
					{
					Heading(\$lines[$i], \$lines[$i - 1],
						$underline, \@jumpList, $i, \%sectionIdExists);
					}
				else                            # treat like any ordinary line
					{
					$lines[$i] = "<tr><td>" . $lines[$i] . '</td></tr>';
					}
				$justDidHeadingOrHr = 1;
				}
			else
				{
				# MathJax: see intramine_viewer.pl#2270 as well.
				my $justDidSomeMathJax = 0;
				if (   (index($lines[$i], '$$') == 0 && $lines[$i] !~ m!^\$\$\w!)
					|| index($lines[$i], '\[') == 0
					|| index($lines[$i], '\begin') == 0)
					{
					# The goal is to collect all consecutive "math" lines
					# in a single cell, wrapped in a separate <table>. That because
					# MathJax has starting XML for each chunk that says "hello I am
					# pretending to be a table row".
					my $startDelimiter = '';
					my $endDelimiter   = '';
					my $remStart       = '';
					my $remEnd         = '';
					if (index($lines[$i], '$$') == 0)
						{
						$startDelimiter = '$$';
						$remStart       = qr!^\s*\$\$!;
						$endDelimiter   = '$$';
						$remEnd         = qr!\s*\$\$\s*$!;
						}
					elsif (index($lines[$i], '\[') == 0)
						{
						$startDelimiter = '\[';
						$remStart       = qr!^\s*\\\[!;
						$endDelimiter   = '\]';
						$remEnd         = qr!\s*\\\]\s*$!;
						}
					elsif (index($lines[$i], '\begin') == 0)
						{
						# Leave these in, they are needed.
						$startDelimiter = '\begin';
						$remStart       = '';         #qr!^\\\begin(\{\w+})?!;
						$endDelimiter   = '\end';
						$remEnd         = '';         #qr!\s*\\end(\{\w+})?\s*$!;
						}

					if ($endDelimiter ne '')
						{
						# Block quoted with '>'? If so, the first line has been stripped
						# of those, we need to also strip any additional lines
						# while picking up on the end delimiter. Fun.
						my $weAreIndented           = defined($equationBqLevelForI{$i}) ? 1 : 0;
						my $indentDivStartWithClass = '';
						my $indentDivEndWithClass   = '';
						if ($weAreIndented)
							{
							my $indentLevel =
								($equationBqLevelForI{$i} > 0)
								? $equationBqLevelForI{$i}
								: '';
							my $eqIndentClassName = $bqBaseClass . '_eq_fn' . $indentLevel;
							$indentDivStartWithClass = "<div class='$eqIndentClassName'>";
							$indentDivEndWithClass   = "</div>";
							}

						# Now find the line with the end delimiter.
						my $iInitial = $i;
						if (index($lines[$i], $endDelimiter, 2) > 0)
							{
							#$lines[$i] = "<tr><td>" . $lines[$i] . '</td></tr>';
							}
						else
							{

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

							# Do the last line.
							#$lines[$iInitial] .= "\n" . $lines[$i] . "\n" . '</td></tr>';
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

								$lines[$iInitial] .= "\n" . $lines[$i] . "\n";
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

								$lines[$iInitial] .= "\n" . $lines[$i - 1] . "\n";
								$lines[$i - 1] = '';
								}
							}
						# Wrap it in a table.
						my $startMath = '';
						my $endMath   = '';
						if ($thisIsInAFootnote == 2)    # In a footnote popup
							{
							# Strip the start/end delimiters, put in "custom" delimiters.
							# TEST ONLY
							#my $starter = substr($lines[$iInitial], 0, 20);
							#my $ender   = substr($lines[$iInitial], length($lines[$iInitial]) - 20);
							#print("|$starter|, |$ender|\n");
							# if ($lines[$iInitial] =~ m!^$remStart!)
							# 	{
							# 	print("Matched S|$startDelimiter|\n");
							# 	}
							# if ($lines[$iInitial] =~ m!$remEnd\s*$!)
							# 	{
							# 	print("Matched E|$endDelimiter|\n");
							# 	}

							# if (index($lines[$iInitial], '\begin{align}') == 0)
							# 	{
							# 	print("BEGIN ALIGN SEEN.\n");
							# 	}

							$lines[$iInitial] =~ s!$remStart!!;
							$lines[$iInitial] =~ s!$remEnd!!;
							$startMath = 'XSTART_MATHX';
							$endMath   = 'XEND_MATHX';
							}

						$lines[$iInitial] =
"</tbody></table>$indentDivStartWithClass<table><tbody><tr><td>\n$startMath"
							. $lines[$iInitial]
							. "$endMath</td></tr></tbody></table>$indentDivEndWithClass<table class='imt'><tbody>";
						}
					}
				else
					{
					if ($lines[$i] eq '')
						{
						$lines[$i] = "<tr><td>" . '&nbsp;' . '</td></tr>';
						$justDidHeadingOrHr = 0;
						}
					else
						{
						$lines[$i] = "<tr><td>" . $lines[$i] . '</td></tr>';
						$justDidHeadingOrHr = 0;
						}
					}
				}
			}
		else
			{
			# Put contents in table cell.
			$lines[$i] = "<tr><td>" . $lines[$i] . '</td></tr>';
			$justDidHeadingOrHr = 0;
			}
		++$lineNum;
		}

	# Tables, see below.
	if ($haveGlossTables)
		{
		PutTablesInText(\@lines, \%bqLineIIsIndented);
		}

	if ($haveToothpickTables)
		{
		PutToothpickTablesInText(\@lines, \%bqLineIIsIndented);
		}

	# Put in web links and double-quoted full path links.
	for (my $i = 0 ; $i < @lines ; ++$i)
		{
		AddLinks(
			\${lines [$i]},             $serverAddr,       $mainServerPort,
			$inlineImages,              $contextDir,       $callbackFullPath,
			$callbackFullDirectoryPath, $doNotCacheImages, $shortenDisplayedLinkNames
		);
		}

	# Put $footnoteBodyClass on all <tr elements
	if ($footnoteBodyClass ne '')
		{
		for (my $i = 0 ; $i < @lines ; ++$i)
			{
			$lines[$i] =~ s!<tr!<tr$footnoteBodyClass!;
			}
		}

	# Block quotes: add class reflecting block quote level.
	# TABLE rows can have more than two cells, either td or th.
	my $numBlockQuoteLines = @bqLineNumber;
	my $weAreInATable      = 0;
	for (my $i = 0 ; $i < $numBlockQuoteLines ; ++$i)
		{
		my $lineI   = $bqLineNumber[$i];
		my $bqClass = $bqLevelClass[$i];
		BlockQuoteFootnote(\${lines [$lineI]}, $bqClass, \$weAreInATable);
		}
	# Remove empty tables.
	for (my $i = 1 ; $i < $numBlockQuoteLines ; ++$i)
		{
		my $lineI = $bqLineNumber[$i];
		if (   $lines[$lineI] =~ m!^</tbody></table>!
			&& $lines[$lineI - 1] =~ m!<table class='imt'><tbody>$!)
			{
			$lines[$lineI] =~ s!^</tbody></table>!!;
			$lines[$lineI - 1] =~ s!<table class='imt'><tbody>$!!;
			}
		elsif ($lines[$lineI] =~ m!^</tbody></table>!
			&& $lines[$lineI - 1] =~ m!<table><tbody>$!)
			{
			$lines[$lineI] =~ s!^</tbody></table>!!;
			$lines[$lineI - 1] =~ s!<table><tbody>$!!;
			}
		}


	# Try using &quot; - seems to work.
	$$contentsR .=
		  "<div class=&quot;gloss_div&quot;><table><tbody>"
		. join("\n", @lines)
		. "</tbody></table></div>";

	if ($doEscaping)
		{
		$$contentsR = horribleEscape($$contentsR);
		}
}

# Block quotes: indent, vertical stripe, a bit of background color.
sub BlockQuoteFootnote {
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
			# my $tableClass = substr($bqClass, 0, 1) . 't' . substr($bqClass, 2);
			# if (index($line, "<table class=", $tdPos) > 0)
			# 	{
			# 	my $beforeT = substr($line, 0, $tdPos + 14);
			# 	my $afterT  = substr($line, $tdPos + 14);
			# 	$line = $beforeT . "$tableClass " . $afterT;
			# 	}
			# else    # no class yet
			# 	{
			# 	my $beforeT = substr($line, 0, $tdPos + 6);
			# 	my $afterT  = substr($line, $tdPos + 6);
			# 	$line = $beforeT . " class='$tableClass'" . $afterT;
			# 	}
			}

		# Do caption. Just background-color.
		my $captionPos = -1;
		if (($captionPos = index($line, "<caption")) > 0)
			{
			# 	# +8 for the length of "<caption".
			my $bqClassApplied = $bqClass;    # . '_as';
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
			# Adjust the 'fakeCaption' class name to produce a larger indent
			# with fakeCaptionIndented, fakeCaptionIndented1 etc. And extend the
			# background-color with a 100% div.
			if (index($line, 'fakeCaption') >= 0)
				{
				# Eg |<tr><td>&nbsp; &nbsp;&nbsp; &nbsp;&nbsp;<span class='fakeCaption'>A footnote table, indented 3</span></td></tr></tbody></table><table class='bordered'><thead>|
				my $indentNum = '';
				if ($bqClass =~ m!(\d)!)
					{
					$indentNum .= $1;
					}
				$line =~ s!fakeCaption!fakeCaptionIndented$indentNum!;
				}

			# Add some background-color and indent (margin-left).
			my $indent = 40;
			if ($bqClass =~ m!(\d)!)
				{
				my $indentLevel = $1;
				$indent += $indentLevel * 20;
				}
			my $marginLeft = $indent . 'px';
			$line =~
s!<table!<div style='background-color: #F2F8F2; width: calc(100% - $marginLeft); margin-left: $marginLeft;'><table!;
			}

		# if ($line =~ m!<div\s+class=['"]INDENTED_TABLE_PLACEHOLDER['"]!)
		# 	{
		# 	$line =~
		# 		s!(<div\s+class=['"])INDENTED_TABLE_PLACEHOLDER(['"])!$1footnote_indented_table$2!;
		# 	}
		}

	elsif (!$$inATableR)
		{
		# Find first and second td/th on line. We need both. Else look for table.
		# OOPS we are in a footnoe, there is no first td/th holding line number.
		my $firstTdPos = index($line, "<td");

		if ($firstTdPos > 0)
			{
			$tdPos = $firstTdPos;

			# Then wrap the line in a new table.
			# Typical line incoming:
			# <tr class='XFOOTNOTEX'><td>This is a test.</td></tr>
			# Put bq_fn, bq1_fn (block quote footnote) class on td,
			# to add background-color.
			# Add a div class bq_fn_div, 1 2 3 etc to indent and add a border.
			my $bFnClass    = $bqClass . '_fn';
			my $bFnDivClass = $bqClass . '_fn_div';

			# TEST ONLY OUT
			if (index($line, "<td class=") > 0)
				{
				# Aso pick up the 11 chars "<td class=['"]]".
				# For unordered lists, the text is wrapped in a <p>:
				# For them, put the div around the whole <p>...</p>
				my $endPPos = index($line, "</p>");
				if ($endPPos > 0)
					{
					# my $beforeP = substr($line, 0, $endPPos + 4);
					# my $afterP  = substr($line, $endPPos + 4);
					# $line = $beforeP . "</div>" . $afterP;
					# # Insert new div after <td>
					# my $tdEndPos = index($line, '>', $tdPos);
					# my $beforeTD = substr($line, 0, $tdEndPos + 1);    # Skip '>'
					# my $afterTD  = substr($line, $tdEndPos + 1);
					# $line     = $beforeTD . "<div class='$bFnDivClass'>" . $afterTD;
					my $beforeTD = substr($line, 0, $firstTdPos + 11);
					my $afterTD  = substr($line, $firstTdPos + 11);
					$line = $beforeTD . "$bFnClass " . $afterTD;
					}
				else
					{
					# Insert new div after <td>
					# my $tdEndPos = index($line, '>', $tdPos);
					# my $beforeTD = substr($line, 0, $tdEndPos + 1);    # Skip '>'
					# my $afterTD  = substr($line, $tdEndPos + 1);
					# $line     = $beforeTD . "<div class='$bFnDivClass'></div>" . $afterTD;
					my $beforeTD = substr($line, 0, $firstTdPos + 11);
					my $afterTD  = substr($line, $firstTdPos + 11);
					$line = $beforeTD . "$bFnClass " . $afterTD;
					}
				}
			else    # no class yet on the first td
				{
				# TEST ONLY OUT
				my $endPPos = index($line, "</p>");
				if ($endPPos > 0)
					{
					# 	# my $beforeP = substr($line, 0, $endPPos + 4);
					# 	# my $afterP  = substr($line, $endPPos + 4);
					# 	# $line = $beforeP . "</div>" . $afterP;
					# 	# # Insert new div after <td>
					# 	# my $tdEndPos = index($line, '>', $tdPos);
					# 	# my $beforeTD = substr($line, 0, $tdEndPos + 1);    # Skip '>'
					# 	# my $afterTD  = substr($line, $tdEndPos + 1);
					# 	# $line = $beforeTD . "<div class='$bFnDivClass'>" . $afterTD;
					# 	# Insert " class='bq'" for the <td
					my $beforeTD = substr($line, 0, $tdPos + 3);
					my $afterTD  = substr($line, $tdPos + 3);
					$line = $beforeTD . " class='$bFnClass'" . $afterTD;
					}
				else
					{
					# 	# Insert new div after <td>
					# 	# my $tdEndPos = index($line, '>', $tdPos);
					# 	# my $beforeTD = substr($line, 0, $tdEndPos + 1);    # Skip '>'
					# 	# my $afterTD  = substr($line, $tdEndPos + 1);
					# 	# $line = $beforeTD . "<div class='$bFnDivClass'></div>" . $afterTD;
					# 	# Insert " class='bq'" for the <td
					my $beforeTD = substr($line, 0, $tdPos + 3);
					my $afterTD  = substr($line, $tdPos + 3);
					$line = $beforeTD . " class='$bFnClass'" . $afterTD;
					}
				}

			# Wrap the line in its own table, with a div to extend background color to the right.
			# Light green, but gray for CODE blocks (at this point signalled by
			# _STARTCB at the start of actual text).
			my $codeStart = index($line, '_STARTCB');
			if ($codeStart >= 0 && $codeStart <= 100)
				# my $codeStart = index($line, '_STARTCB', $tdPos + 13) - $tdPos - 13;
				# if ($codeStart >= 0 && $codeStart <= 20)
				{
				my $indent = 40;
				if ($bqClass =~ m!(\d)!)
					{
					my $indentLevel = $1;
					$indent += $indentLevel * 20;
					}
				my $marginLeft                  = $indent . 'px';
				my $blockQuoteIndentedCodeClass = $bqClass . '_icb';
				$line =
"</tbody></table><div class='$blockQuoteIndentedCodeClass' style='background-color: rgb(243, 243, 243); width: calc(100% - $marginLeft);'><table class='imt'><tbody>"
					. $line
					. "</tbody></table></div><table class='imt'><tbody>";
				}
			else
				{
				$line =
					  "</tbody></table><div class='$bFnDivClass'><table class='imt'><tbody>"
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

# $ImageCache is used only by gloss2html.pl.
# Images for glossary popups are loaded only once, to reduce file size.
# See gloss2html.pl#EndHtmlFile() for the call to GetImageCache()
# That loads the generated JavaScript for the image cache.
# Images are cached below by KeyForCachedImage().
sub InitImageCache {
	$ImageKeyBase    = '__img__cache__';
	$ImageCounter    = 1;
	%KeyForImagePath = ();
	$ImageCache      = "const imageCache = new Map();\n";
}

# Get JS for the imageCache Map, which holds bin64 reps of all
# images in all popup glossary definitions. Goes at bottom of HTML.
sub GetImageCache {
	return ($ImageCache);
}

# Make up an HTML file that shows the video.
# (Used also in gloss2html.pl.)
sub MakeHTMLFileForVideo {
	my ($filePath) = @_;
	my $videoPath = $filePath;
	$filePath =~ s!\.\w+$!.html!;
	if (FileOrDirExistsWide($filePath))
		{
		return;
		}
	my $theBody      = VideoFileTemplate();
	my $justFileName = FileNameFromPath($videoPath);
	my $videoElement = VideoElement($justFileName);
	$theBody =~ s!XTITLEX!$justFileName!;
	$theBody =~ s!XTITLEHEADERX!$justFileName!;
	$theBody =~ s!XFILECONTENTSX!$videoElement!;
	SaveTempVideoFile($filePath, $theBody);
}

# (Used also in gloss2html.pl.)
sub LocationIsImageSubdirectory {
	my ($path, $contextDir) = @_;
	$path = lc($path);
	$path =~ s!\\!/!g;
	my $fileName     = lc(FileNameFromPath($path));
	my $acceptedPath = lc($contextDir . 'images/' . $fileName);
	return ($path eq $acceptedPath);
}

use ExportAbove;

################# Internal subs to the end ###################

# See todo.js#horribleEscape();
sub horribleUnescape {
	my ($text) = @_;

	$text =~ s!XEQRX!\=!g;
	$text =~ s!XDQRX!\"!g;
	$text =~ s!XSQRX!\'!g;
	$text =~ s!XPSRX!\+!g;
	$text =~ s!XPCRX!\%!g;
	$text =~ s!XAMRX!\&!g;
	$text =~ s!XTRX!\t!g;    # true tab, as opposed to \t
	$text =~ s!XBSRX!\\!g;

	return ($text);
}

sub horribleEscape {
	my ($text) = @_;

	$text =~ s!\=!XEQRX!g;
	$text =~ s!\"!XDQRX!g;
	$text =~ s!\'!XSQRX!g;
	$text =~ s!\+!XPSRX!g;
	$text =~ s!\%!XPCRX!g;
	$text =~ s!\&!XAMRX!g;
	$text =~ s!\t!XTRX!g;    # true tab replaced by placeholder
	$text =~ s!\\!XBSRX!g;

	return ($text);
}

# Bold, italic, and special symbols.
sub AddEmphasis {
	my ($lineR) = @_;

	$$lineR =~ s!\&!\&amp;!g;
	$$lineR =~ s!\<!&#60;!g;
	$$lineR =~ s!\&#62;!&gt;!g;

	$$lineR =~ s!\*\!\*(.*?)\*\!\*!<code>$1</code>!g;
	# For italic and bold, avoid a space or tab as the last character,
	# to prevent bolding "*this, but *this doesn't always" etc.
	$$lineR =~ s!\*\*(.*?[^\s])\*\*!<strong>$1</strong>!g;
	$$lineR =~ s!\*(.*?[^\s\*])\*!<em>$1</em>!g;
	$$lineR =~ s!~~([^~]+)~~!<del>$1</del>!g;
	$$lineR =~ s{(?<!\w)___([^\s_](?:.*?_?[^\s_])?)___(?!\w)}{<strong><em>$1</em></strong>}g;
	$$lineR =~ s{(?<!\w)__([^\s_](?:.*?_?[^\s_])?)__(?!\w)}{<strong>$1</strong>}g;
	$$lineR =~ s{(?<!\w)_([^\s_](?:.*?[^\s_])?)_(?!\w)}{<em>$1</em>}g;

	# # ***code*** **bold** *italic*  (NOTE __bold__  _italic_ not done, they mess up file paths).
	# # Require non-whitespace before trailing *, avoiding *this and *that mentions.
	# $$lineR =~ s!\*\*\*([a-zA-Z0-9_. \t'",-].+?[a-zA-Z0-9_.'"-])\*\*\*!<code>$1</code>!g;
	# $$lineR =~ s!\*\*([a-zA-Z0-9_. \t'",-].+?[a-zA-Z0-9_.'"-])\*\*!<strong>$1</strong>!g;
	# $$lineR =~ s!\*([a-zA-Z0-9_. \t'",-].+?[a-zA-Z0-9_.'"-])\*!<em>$1</em>!g;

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
	# Smiling face: &#9786;
	# PEBKAC, ID10T: &#128261;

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
	$$lineR =~
		s!\:\)!<span class='textSymbol' style='color: #FFBF00;'>\&#128578;</span>!;    # or \&#9786;
}

# Bulleted lists start with space? hyphen hyphen* space? then not-a-hyphen, and then anything goes.
# - two levels are supported
#- an unordered list item begins flush left with a '-', '+', or '*'.
# - optionally you can put one or more spaces at the beginning of the line.
#   -- if you put two or more of '-', '+', or '*', eg '--' or '+++', you get a second-level entry.
# To make it prettier in the original text, you can insert spaces at the beginning of the line.
#   A top-level or second-level item can continue in following paragraphs.
# To have the following paragraphs count as part of an item, begin each with one or more tabs/spaces.
# The leading spaces or tabs will be suppressed in the HTML display.
#     ---++** Another second-level item, with excessive spaces.
sub UnorderedList {
	my ($lineR, $unorderedListDepthR) = @_;

	# This is getting complicated. Avoid the last line in a footnote, the
	# one with onclick.
	if (   $$lineR =~ m!^\s*([-+*][-+*]*)\s+([^-].+)$!
		&& $$lineR !~ m!onclick=['"]scrollBackToFootnoteRef\(!)
		{
		# TEST ONLY
		#print("Unordered list: |$$lineR|\n");

		my $listSignal = $1;
		# One 'hyphen' is first level, two 'hyphens' is second level.
		if (length($listSignal) == 1)
			{
			$$unorderedListDepthR = 1;
			$$lineR =
				  '<p class=\'outdent-unordered\'>'
				. '&nbsp;&bull; '
				. $2
				. '</p>';    # &#9830;(diamond) or &bull;
			}
		else
			{
			$$unorderedListDepthR = 2;
			$$lineR =
				  '<p class=\'outdent-unordered-sub\'>'
				. '&#9702; '
				. $2
				. '</p>';    # &#9702; circle, &#9830;(diamond) or &bull;
			}
		}
	elsif ($$unorderedListDepthR > 0 && $$lineR =~ m!^\s+!)
		{
		$$lineR =~ s!^\s+!!;
		if ($$unorderedListDepthR == 1)
			{
			$$lineR = '<p class=\'outdent-unordered-continued\'>' . $$lineR . '</p>';
			}
		else
			{
			$$lineR = '<p class=\'outdent-unordered-sub-continued\'>' . $$lineR . '</p>';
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
sub OrderedList {
	my ($lineR, $listNumberR, $subListNumberR) = @_;

	# A major list item, eg "3.":
	if ($$lineR =~ m!^\s*(\d+|\#)\. +(.+?)$!)
		{
		my $suggestedNum = $1;
		my $trailer      = $2;
		if ($suggestedNum eq '#')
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
		my $class = (length($suggestedNum) > 1) ? "ol-2" : "ol-1";
		$$lineR = "<p class='" . $class . "'>" . "$$listNumberR. $trailer" . '</p>';
		}
	# A minor entry, eg "3.1":
	elsif ($$lineR =~ m!^\s*(\d+|\#)\.(\d+|\#) +(.+?)$!)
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
			my $class = (length($$subListNumberR) > 1) ? "ol-2-2" : "ol-2-1";
			$$lineR =
				"<p class='" . $class . "'>" . "$$listNumberR.$$subListNumberR $trailer" . '</p>';
			}
		else
			{
			my $class = (length($$subListNumberR) > 1) ? "ol-1-2" : "ol-1-1";
			$$lineR =
				"<p class='" . $class . "'>" . "$$listNumberR.$$subListNumberR $trailer" . '</p>';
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
				my $class = (length($$subListNumberR) > 1) ? "ol-2-2-c" : "ol-2-1-c";
				$$lineR = "<p class='" . $class . "'>" . $$lineR . '</p>';
				}
			else
				{
				my $class = (length($$subListNumberR) > 1) ? "ol-1-2-c" : "ol-1-1-c";
				$$lineR = "<p class='" . $class . "'>" . $$lineR . '</p>';
				}
			}
		else
			{
			my $class = (length($$listNumberR) > 1) ? "ol-2-c" : "ol-1-c";
			$$lineR = "<p class='" . $class . "'>" . $$lineR . '</p>';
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
	my ($lineR, $lineNum, $thisIsInAFootnote) = @_;

	my $thick = ($$lineR =~ m!^\=\=\=\=?!) ? 1 : 0;

	if ($thisIsInAFootnote)
		{
		my $link       = '';
		my $contextDir = $COMMONIMAGESDIR;
		my $width      = '98%';

		if ($thick)
			{
			my $fileName = 'mediumrule4.png';
			my $height   = 6;
			ImageLinkQuoted($fileName, $contextDir, \$link, $width, $height);
			}
		else
			{
			my $fileName = 'slimrule4.png';
			my $height   = 3;
			ImageLinkQuoted($fileName, $contextDir, \$link, $width, $height);
			}

		$$lineR = "<tr><td>$link</td></tr>";
		}
	else
		{
		if ($thick)
			{
			$$lineR = "<tr><td><div class='divhrThick'></div></td></tr>";
			}
		else
			{
			$$lineR = "<tr><td><hr></td></tr>";
			}
		}

	return;

	# <hr> equivalent for three or four === or --- or ~~~
	# If it's === or ====, use a slightly thicker rule.
	my $imageName = ($$lineR =~ m!^\=\=\=\=?!)        ? 'mediumrule4.png' : 'slimrule4.png';
	my $height    = ($imageName eq 'mediumrule4.png') ? 6                 : 3;
	$$lineR =
"<tr><td class=&quot;vam&quot;><img style=&quot;display: block;&quot; src=&quot;$imageName&quot; width=&quot;98%&quot; height=&quot;$height&quot; /></td></tr>";
	# 	$$lineR =
	# "<tr><td class='vam'><img style='display: block;' src='$imageName' width='98%' height='$height' /></td></tr>";
}

# Heading(\$lines[$i], \$lines[$i-1], $underline, \@jumpList, $i, \%sectionIdExists);
# Note if doing underlined header then line before will have td etc, but
# if doing # header then the line we're on will be plain text.
# Note line counts as # header only if the #'s are followed by at least one space.
# Added Feb 2024, require blank line before # header, except at doc start (see above).
sub Heading {
	my ($lineR, $lineBeforeR, $underline, $jumpListA, $i, $sectionIdExistsH) = @_;

	# Use text of header for anchor id if possible.
	my $isHashedHeader    = 0;    #  ### header vs underlined header
	my $beforeHeader      = '';
	my $headerProper      = '';
	my $afterHeader       = '';
	my $headerLevel       = 0;
	my $weHaveALineNumber = 1;
	if (defined($lineBeforeR) && $$lineBeforeR !~ m!^<tr id='R\d+'>!)
		{
		$weHaveALineNumber = 0;
		}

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
	elsif ($$lineBeforeR =~ m!^(<tr id='R\d+'><td[^>]*></td><td>)(.*?)(</td></tr>)$!
		|| $$lineBeforeR =~ m!^(<tr><td[^>]*></td><td>)(.*?)(</td></tr>)$!
		|| $$lineBeforeR =~ m!^(<tr><td[^>]*>)(.*?)(</td></tr>)$!)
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

	my ($jumperHeader, $id) = GetJumperHeaderAndId($headerProper, $jumpListA, $sectionIdExistsH);

	my $contentsClass = 'h' . $headerLevel;

	# For ### hash headers we link to $i+1, for underlined link to $i.
	# im-text-ln is short for IntraMine text line.
	# Note $i is 0-based, but im-text-ln is 1-based, so $i refers to line $i-1.
	if ($isHashedHeader)
		{
		if ($weHaveALineNumber)
			{
			++$i;    # $i is now a 1-based line number.
			my $rowID = 'R' . $i;
			$$lineR =
				  "<tr id='$rowID'><td n='$i'></td><td>"
				. "<$contentsClass id=\"$id\">$headerProper</$contentsClass>"
				. '</td></tr>';
			}
		else    # in a footnote body, no line number
			{
			$$lineR =
				  "<tr><td n='$i'></td><td>"
				. "<$contentsClass id=\"$id\">$headerProper</$contentsClass>"
				. '</td></tr>';
			}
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
	my ($headerProper, $jumpListA, $sectionIdExistsH) = @_;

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
	$id =~ s!\s+!_!g;
	# File links can have &nbsp; Strip any leading ones, and convert the rest to _.
	$id =~ s!^&nbsp;!!;
	$id =~ s!&nbsp;!_!g;
	$id =~ s!_+$!!;
	# Quotes don't help either.
	$id =~ s!['"]!!g;
	# Remove unicode symbols from $id, especially the ones inserted by markdown above, to make
	# it easier to type the headers in links.
	# Eg 'server swarm.txt#TODO_List' for header '&#127895;TODO List'.
	$id =~ s!\&#\d+;!!g;    # eg &#9755;

	if ($id eq '' || defined($sectionIdExistsH->{$id}))
		{
		my $anchorNumber = @$jumpListA;
		$id = "hdr_$anchorNumber";
		}
	$sectionIdExistsH->{$id} = 1;

	return ($jumperHeader, $id);
}

# Where a line begins with TABLE, convert lines following TABLE that contain tab(s)
# into an HTML table.
# NOTE here "tab" means \t rather than an actual tab.
# We have already put in line numbers and <tr> with <td> for the line numbers and contents proper,
# see just above.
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
	my ($lines_A, $bqLineIsIndentedH) = @_;
	my $numLines = @$lines_A;
	my %alignmentString;
	$alignmentString{'L'} = " class='left_cell'";
	$alignmentString{'R'} = " class='right_cell'";
	$alignmentString{'C'} = " class='centered_cell'";

	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		# TEST ONLY
		# if (index($lines_A->[$i], 'TABLE') >= 0)
		# 	{
		# 	print("T:|$lines_A->[$i]|\n");
		# 	}

		if (   $lines_A->[$i] =~ m!^<tr><td>TABLE(</td>|[_ \t:.-])!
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
			StartNewTable($lines_A, $tableStartIdx, \@cellMaximumChars, $numColumns,
				$bqLineIsIndentedH);

			# Main pass, make the table rows.
			$idx = $startIdx;
			$idx = DoTableRows($idx, $numLines, $lines_A, $numColumns, \%alignmentString);

			# Stop/start table on the last line matched.
			$lines_A->[$idx - 1] = $lines_A->[$idx - 1] . '</tbody></table></div><table><tbody>';
			}    # if TABLE
		}    # for (my $i = 0; $i <$numLines; ++$i)
}

# Check first few rows, determine maximum number of columns and length of each cell.
sub GetMaxColumns {
	my ($idx, $numLines, $lines_A, $numColumnsR, $cellMaximumChars_A) = @_;

	my $rowsChecked = 0;
	while ($idx < $numLines && $lines_A->[$idx] =~ m!\t! && ++$rowsChecked <= 4)
		{
		$lines_A->[$idx] =~ m!^<tr><td>(.+?)</td></tr>!;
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
	my ($lines_A, $tableStartIdx, $cellMaximumChars_A, $numColumns, $bqLineIsIndentedH) = @_;

	if ($lines_A->[$tableStartIdx] =~ m!TABLE[_ \t:.-]+\S!)
		{
		my $isIndented       = (defined($bqLineIsIndentedH->{$tableStartIdx})) ? 1   : 0;
		my $placeHolderClass = ($isIndented) ? " class='INDENTED_TABLE_PLACEHOLDER'" : "";
		# Use supplied text after TABLE as table "caption".
		if ($lines_A->[$tableStartIdx] =~ m!^(<tr><td>)TABLE[_ \t:.-]+(.+?)(</td></tr>)!)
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
"$pre$post</tbody></table><div$placeHolderClass><table class='bordered'><caption>$caption</caption><thead>";
				}
			else
				{
				$lines_A->[$tableStartIdx] =
"$pre&nbsp; &nbsp;&nbsp; &nbsp;&nbsp;<span class='fakeCaption'>$caption</span>$post</tbody></table><div$placeHolderClass><table class='bordered'><thead>";
				}
			}
		else
			{
			# Probably a maintenance failure. Struggle on.
			$lines_A->[$tableStartIdx] =
"<tr class='shrunkrow'><td></td></tr></tbody></table><div$placeHolderClass><table class='bordered'><thead>";
			}
		}
	else    # no caption
		{
		$lines_A->[$tableStartIdx] =
			"<tr class='shrunkrow'><td></td></tr></tbody></table><table class='bordered'><thead>";
		}
}

sub DoTableRows {
	my ($idx, $numLines, $lines_A, $numColumns, $alignmentString_H) = @_;

	my $isFirstTableContentLine = 2;    # Allow up to two headers rows up top.
	while ($idx < $numLines && $lines_A->[$idx] =~ m!\t!)
		{
		# Grab line number and content.
		$lines_A->[$idx] =~ m!^<tr><td>(.+?)</td></tr>!;
		#my $lineNum = $1;
		my $content = $1;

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
			$newLine = "<tr class='reallyshrunkrow'>";
			$newLine .= "<td></td>" x $numColumns;
			$newLine .= "</tr>";
			}
		else
			{

			#my $rowID = 'R' . $lineNum;
			$newLine = "<tr>";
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

sub PutToothpickTablesInText {
	my ($lines_A, $bqLineIsIndentedH) = @_;
	my $numLines = @$lines_A;
	my %alignmentString;
	$alignmentString{'L'} = " class='left_cell'";
	$alignmentString{'R'} = " class='right_cell'";
	$alignmentString{'C'} = " class='centered_cell'";
	my $lastDataIdx = 0;

	for (my $i = 0 ; $i < $numLines ; ++$i)
		{
		# With $i indexing the header line, look for a following line of pure |-: characters
		# (alignment line). There might be a second header line just above $i.
		# Num columns in header and alignment must agree or no table.
		if (   $i < $numLines - 1
			&& $lines_A->[$i + 1] =~ m!^<tr><td>([+= |:\-]+)</td></tr>!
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
			$lines_A->[$idx + 1] = "</head><tbody><tr class='reallyshrunkrow'>";
			$lines_A->[$idx + 1] .= "<td></td>" x $numColumns;
			$lines_A->[$idx + 1] .= "</tr>";
			# Start the table, with optional title.
			StartNewToothpickTable($lines_A, $startIdx, $bqLineIsIndentedH);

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

			$i           = $dataIdx;
			$lastDataIdx = $dataIdx;
			}
		}

}

# $tableStartIdx is the index of the first header row (there might be a following one).
# Here we're just getting the new table started on the first header row.
sub StartNewToothpickTable {
	my ($lines_A, $tableStartIdx, $bqLineIsIndentedH) = @_;
	my $isIndented       = (defined($bqLineIsIndentedH->{$tableStartIdx})) ? 1   : 0;
	my $placeHolderClass = ($isIndented) ? " class='INDENTED_TABLE_PLACEHOLDER'" : "";

	$lines_A->[$tableStartIdx] =
		"</tbody></table><div$placeHolderClass><table class='bordered'><thead>"
		. $lines_A->[$tableStartIdx];
}

sub InsertToothpickCaption {
	my ($lines_A, $startIdx, $caption) = @_;
	$caption =~ s!^\[!!;
	$caption =~ s!\]$!!;
	$lines_A->[$startIdx] =~
s!<table class='bordered'><thead>!<table class='bordered'><caption>$caption</caption><thead>!;
}

sub EndToothpickTable {
	my ($lines_A, $idx, $numLines) = @_;
	# Stop/start table on the last line matched.
	# No start of new table if we're at the bottom.
	if ($idx == $numLines)
		{
		$lines_A->[$idx - 1] = $lines_A->[$idx - 1] . '</tbody></table></div>';
		}
	else
		{
		$lines_A->[$idx - 1] = $lines_A->[$idx - 1] . '</tbody></table></div><table><tbody>';
		}
}

sub JustOneBlankLine {
	my ($lines_A, $dataIdx, $numLines) = @_;
	my $result             = 0;
	my $currentLineIsBlank = 0;
	if ($lines_A->[$dataIdx] =~ m!^<tr><td>(.*?)</td></tr>!)
		{
		my $content = $1;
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
			if ($lines_A->[$dataIdx + 1] =~ m!^<tr><td>(.+?)</td></tr>!)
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
							if ($lines_A->[$lookAheadIdx] =~ m!^<tr><td>([+= |:\-]+)</td></tr>!)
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
	my $content = '';

	if ($lines_A->[$idx] =~ m!^<tr><td>(.+?)</td></tr>!)
		{
		$content = $1;
		}
	else
		{
		# Treat as a blank line (stop start tbody too) and return.
		my $newLine = "</tbody><tbody><tr class='reallyshrunkrow'>";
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
	my $newLine            = "<tr>";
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
		$line =~ m!^<tr><td>(.+?)</td></tr>!;
		my $content = $1;
		# TEST ONLY
		#print("Content: <$content>\n");
		$content =~ s!^\s*\|\s*!!;
		$content =~ s!\s*\|\s*$!!;
		#print("Trimmed: <<$content>>\n");
		$count = ($content =~ tr/\|//);
		#print("\$count: $count\n");
		}

	$line = $lines_A->[$idx + 1];
	my $count2 = -1;
	if (index($line, '|') >= 0)
		{
		$line =~ m!^<tr><td>(.+?)</td></tr>!;
		my $content = $1;
		$content =~ s!^\s*\|\s*!!;
		$content =~ s!\s*\|\s*$!!;
		$count2 = ($content =~ tr/\|//);
		# This is the alignment line.
		my @cells = split(/\|/, $content);
		for (my $i = 0 ; $i < @cells ; ++$i)
			{
			# Trim leading and trailing space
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

# Put in links to
# - web pages
# - double-quoted full paths to text files
# - double-quoted full paths to images
# - if $callbackFullPath is provided, gives full path for a file specifier
#   (a partial path with possibly missing or scrambled dir names) - not supported by ToDo.
# - similarly, if $callbackFullDirectoryPath is provided then directory specifiers
# will be turned into full directory paths.
# For the file links to function, IntraMine's Viewer must be running.
# The ToDo page has no "context" and the Linker is not guaranteed to be running,
# so links are a bit limited.
# For the call from gloss2html.pl, these are undef:
#  $serverAddr, $mainServerPort, $callbackFullPath, $callbackFullDirectoryPath.
sub AddLinks {
	my (
		$txtR,                      $serverAddr,       $mainServerPort,
		$inlineImages,              $contextDir,       $callbackFullPath,
		$callbackFullDirectoryPath, $doNotCacheImages, $shortenDisplayedLinkNames
	) = @_;
	my $line = $$txtR;
	my @repStr;
	my @repLen;
	my @repStartPos;

	my $previousEndPos = 0;
	my $haveGoodMatch  = 0;

	while ($line =~
m!((\"([^"]+)(#[^"]+)?\")|(\'([^']+)(#[^']+)?\')|(&amp;#8216;(.+?)&amp;#8216;)|(&amp;quot;(.+?)&amp;quot;)|((https?://([^\s)<\"](?\!ttp:))+)))!g
		)
		{
		my $startPos     = $-[0];
		my $endPos       = $+[0];    # pos of char after end of entire match
		my $ext          = $1;       # double-quoted chunk, or url
		my $entityQuote1 = $9;
		my $entityQuote2 = $11;

		$haveGoodMatch = 0;

		my $haveQuotation = ((index($ext, '"') == 0) || (index($ext, "'") == 0));
		my $quoteChar     = '';
		if ($haveQuotation)
			{
			# Trim quotes and pick up $quoteChar.
			$quoteChar = substr($ext, 0, 1);
			$ext       = substr($ext, 1);
			$ext       = substr($ext, 0, length($ext) - 1);
			#print("Have regular quotation\n");
			}
		else
			{
			if (defined($entityQuote1))
				{
				$ext           = $entityQuote1;
				$haveQuotation = 1;
				$quoteChar     = '&amp;#8216;';    # s.b. $quoteChars, sorry.
												   #print("Quot: |$entityQuote1|\n");
				}
			elsif (defined($entityQuote2))
				{
				$ext           = $entityQuote2;
				$haveQuotation = 1;
				$quoteChar     = '&amp;quot;';
				#print("Quot: |$entityQuote2|\n");
				}
			}

		my $haveURL = (index($ext, 'http') == 0);
		my $url     = $haveURL ? $ext : '';
		if ($haveURL)
			{
			RememberUrlGloss($url, $haveQuotation, $quoteChar, $startPos, \@repStr, \@repLen,
				\@repStartPos);
			$haveGoodMatch = 1;
			}
		else
			{
			# A spurious tab can sneak in if there's a literal \t in a path,
			# such as C:\temp\file.xt.
			# Change it to a forward slash (it won't be displayed).
			# This is a case where a regex won't work, due to the enclosing "while" regex above.
			# Or maybe I'm just dumb.
			my $extOriginal = $ext;
			$ext = str_replace("\t", '/t', $ext);

			# File path (trim #anchor) and check it's a path to an existing file.
			my $pathToCheck = $ext;

			my $anchorPos = index($ext, '#');
			if ($anchorPos > 0)
				{
				$pathToCheck = substr($ext, 0, $anchorPos);
				}

			my $fileExtension = '';
			if ($pathToCheck =~ m!\.(\w+)$!)
				{
				$fileExtension = $1;
				}

			my $isFullKnownPath = 0;    #(FileOrDirExistsWide($pathToCheck) == 1);
			if (($pathToCheck =~ m!^[a-zA-Z:]! || index($pathToCheck, "//") == 0)
				&& FileOrDirExistsWide($pathToCheck) == 1)
				{
				$isFullKnownPath = 1;
				}

			my $fullFilePath = $pathToCheck;
			if (defined($callbackFullPath))
				{
				my $fullPath = $callbackFullPath->($fullFilePath, $contextDir);
				if ($fullPath ne '')
					{
					$isFullKnownPath = 1;
					$fullFilePath    = $fullPath;
					}
				}
			if (!$isFullKnownPath && $contextDir ne "")
				{
				my $fullPath = $contextDir . $fullFilePath;
				if (FileOrDirExistsWide($fullPath) == 1)
					{
					$isFullKnownPath = 1;
					$fullFilePath    = $fullPath;
					}
				else
					{
					# Allow link if it's an html file and it doesn't exist (yet)
					# but the .txt version does: trust it will later be created.
					# This typically happens when using the Glosser service to
					# convert a folder and a new .txt file has been added but
					# the reference in text is to the anticipated .html version.
					if ($fullPath =~ m!\.html?$!i)
						{
						my $altPath = $fullPath;
						$altPath =~ s!\.html?$!.txt!;
						if (FileOrDirExistsWide($altPath) == 1)
							{
							$isFullKnownPath = 1;
							$fullFilePath    = $fullPath;
							}
						}
					}
				}
			if (!$isFullKnownPath && IsImageExtensionNoPeriod($fileExtension))
				{
				$fullFilePath = ImageFileNamePath($pathToCheck, $contextDir);
				if ($fullFilePath ne '')
					{
					$isFullKnownPath = 1;
					}
				}

			if (!$isFullKnownPath && IsVideoExtensionNoPeriod($fileExtension))
				{
				$fullFilePath = VideoFileNamePath($pathToCheck, $contextDir);
				if ($fullFilePath ne '')
					{
					MakeHTMLFileForVideo($fullFilePath);
					$isFullKnownPath = 1;
					}
				}

			if ($isFullKnownPath && $fileExtension ne '')
				{
				RememberTextOrImageFileMentionGloss(
					$extOriginal,      $fullFilePath,  $serverAddr,
					$mainServerPort,   $haveQuotation, $quoteChar,
					$startPos,         \@repStr,       \@repLen,
					\@repStartPos,     $inlineImages,  $contextDir,
					$doNotCacheImages, $shortenDisplayedLinkNames
				);
				$haveGoodMatch = 1;
				}
			else    # possibly a directory
				{
				my $dirFullPath    = '';
				my $trimmedDirPath = $pathToCheck;
				$trimmedDirPath =~ s!\\!/!g;
				# Remove any starting or trailing slashes.
				$trimmedDirPath =~ s!^/!!;
				$trimmedDirPath =~ s!/$!!;
				# Lower case
				$trimmedDirPath = lc($trimmedDirPath);

				if (defined($callbackFullDirectoryPath))
					{
					$dirFullPath = $callbackFullDirectoryPath->($trimmedDirPath, $contextDir);
					}
				else
					{
					if (FileOrDirExistsWide($trimmedDirPath) == 2)
						{
						$dirFullPath = $trimmedDirPath;
						}
					}

				if ($dirFullPath ne '')
					{
					RememberDirMentionGloss(
						$extOriginal,    $dirFullPath,   $serverAddr,
						$mainServerPort, $haveQuotation, $quoteChar,
						$startPos,       \@repStr,       \@repLen,
						\@repStartPos,   $shortenDisplayedLinkNames
					);
					$haveGoodMatch = 1;
					}
				}
			}

		if (!$haveGoodMatch)
			{
			pos($line) = $startPos + 1;
			}
		}

	my $numReps = @repStr;
	if ($numReps)
		{
		DoTextRepsGloss($numReps, \@repStr, \@repLen, \@repStartPos, $txtR);
		}
}

# Look around for a full path to the supplied partial image path ($fileName).
# Return a full path to an existing file, or ''.
sub ImageFileNamePath {
	my ($fileName, $contextDir) = @_;
	my $filePath = '';

	for (my $pass = 1 ; $pass <= 2 ; ++$pass)
		{
		if ($pass == 2)
			{
			if ($filePath eq '')
				{
				my $justFileName = FileNameFromPath($fileName);
				if ($justFileName eq $fileName)
					{
					last;
					}
				else
					{
					$fileName = $justFileName;
					}
				}
			else
				{
				last;
				}
			}

		if (defined($IMAGESDIR) && FileOrDirExistsWide($IMAGESDIR . $fileName) == 1)
			{
			$filePath = $IMAGESDIR . $fileName;
			}
		elsif (defined($COMMONIMAGESDIR)
			&& $COMMONIMAGESDIR ne ''
			&& FileOrDirExistsWide($COMMONIMAGESDIR . $fileName) == 1)
			{
			$filePath = $COMMONIMAGESDIR . $fileName;
			}
		elsif ($contextDir ne '' && FileOrDirExistsWide($contextDir . $fileName) == 1)
			{
			$filePath = $contextDir . $fileName;
			}
		elsif ($contextDir ne '' && FileOrDirExistsWide($contextDir . 'images/' . $fileName) == 1)
			{
			$filePath = $contextDir . 'images/' . $fileName;
			}
		}

	return ($filePath);
}

# Create an HTML file that will load the video, return the actual video file path.
sub VideoFileNamePath {
	my ($fileName, $contextDir) = @_;
	my $filePath = '';
	# Only videos in the /images/ directory are linkable.
	my $justFileName = FileNameFromPath($fileName);
	if ($contextDir ne '' && FileOrDirExistsWide($contextDir . 'images/' . $justFileName) == 1)
		{
		$filePath = $contextDir . 'images/' . $justFileName;
		}
	if ($filePath eq '')
		{
		return ('');
		}

	return ($filePath);
}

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


sub VideoElement {
	my ($fileName) = @_;

	my $theBody = <<'FINIS';
<video controls>
  <source src="XFILEPATHX"XMIMETYPEX />
  <p>Sorry, your browser doesn't support this video.</p>
</video>
FINIS

	$theBody =~ s!XFILEPATHX!./$fileName!;
	my $mimeType    = VideoMimeTypeForFileName($fileName);
	my $mimeTypeAtt = '';
	if ($mimeType ne '')
		{
		$mimeTypeAtt = " type='$mimeType'";
		}
	$theBody =~ s!XMIMETYPEX!$mimeTypeAtt!;

	return ($theBody);
}


sub VideoMimeTypeForFileName {
	my ($fileName) = @_;
	my $mimeType = '';
	# mime type isn't really needed.
	return ($mimeType);

	# $fileName =~ m!\.([^.]+)$!;
	# my $ext = $1;
	# $ext ||= '';

	# if (defined($VideMimeTypeForExtension{$ext}))
	# 	{
	# 	$mimeType = $VideMimeTypeForExtension{$ext};
	# 	}

	# return($mimeType);
}


sub SaveTempVideoFile {
	my ($filePath, $theBody) = @_;
	WriteUTF8FileWide($filePath, $theBody);
}

# From http://www.bin-co.com/perl/scripts/str_replace.php.
# Replace a string without using RegExp.
sub str_replace {
	my $replace_this = shift;
	my $with_this    = shift;
	my $string       = shift;

	my $length = length($string);
	my $target = length($replace_this);

	for (my $i = 0 ; $i < $length - $target + 1 ; $i++)
		{
		if (substr($string, $i, $target) eq $replace_this)
			{
			$string = substr($string, 0, $i) . $with_this . substr($string, $i + $target);
			#		return $string; # Commented out to do global replace.
			}
		}
	return $string;
}

sub RememberUrlGloss {
	my ($url, $haveQuotation, $quoteChar, $startPos, $repStrA, $repLenA, $repStartPosA) = @_;

	$url =~ s!\&amp;quot;.?.?.?.?.?$!!;
	$url =~ s![.,:;?\!\)\] \t\-]$!!;
	if (length($url) < 10)
		{
		return;
		}
	my $displayedURL = $url;
	if ($haveQuotation)
		{
		$displayedURL = $quoteChar . $displayedURL . $quoteChar;
		}

	my $repLength = length($displayedURL);
	$displayedURL = TextWithSpanBreaks($displayedURL, 28);
	my $repString        = "<a href='$url' target='_blank'>$displayedURL</a>";
	my $repStartPosition = $startPos;
	push @$repStrA,      $repString;
	push @$repLenA,      $repLength;
	push @$repStartPosA, $repStartPosition;
}

# Break up long text using <span>. This allows a browser
# to break long lines that don't have spaces etc.
# This could be better (eg break on slashes or words) but it's good enough.
sub TextWithSpanBreaks {
	my ($text, $maxPartLength) = @_;
	my $lineBreaker  = '<span class="noshow"></span>';
	my $textLen      = length($text);
	my $excessLength = $textLen - $maxPartLength;

	if ($excessLength <= 0)
		{
		return ($text);
		}

	my $result = '';

	while (length($text) >= $maxPartLength)
		{
		$result .= substr($text, 0, $maxPartLength);
		$text = substr($text, $maxPartLength);
		if ($text ne '')
			{
			$result .= $lineBreaker;
			}
		}
	if ($text ne '')
		{
		$result .= $text;
		}

	return ($result);
}

# Push link replacement details into $repStrA, $repLenA, $repStartPosA arrays.
# $repStrA: the replacement text for the link
# $repStartPosA: where the replacement starts in the original text
# $repLenA: length of text being replaced.
sub RememberTextOrImageFileMentionGloss {
	my (
		$extOriginal,      $fullFilePath,  $serverAddr,
		$mainServerPort,   $haveQuotation, $quoteChar,
		$startPos,         $repStrA,       $repLenA,
		$repStartPosA,     $inlineImages,  $contextDir,
		$doNotCacheImages, $shortenDisplayedLinkNames
	) = @_;

	my $ext = $extOriginal;    # $ext for href, $extOriginal when caculating $repLength
	$ext = str_replace("\t", '/t', $ext);
	my $pathToCheck   = $ext;
	my $anchorWithNum = '';
	my $anchorPos     = index($ext, '#');
	if ($anchorPos > 0)
		{
		$pathToCheck   = substr($ext, 0, $anchorPos);
		$anchorWithNum = substr($ext, $anchorPos);
		}

	my $anchorLength      = length($anchorWithNum);
	my $doingQuotedPath   = $haveQuotation;
	my $longestSourcePath = $pathToCheck;
	my $bestVerifiedPath  = $longestSourcePath;
	my $fileExtension     = '';
	if ($pathToCheck =~ m!\.(\w+)$!)
		{
		$fileExtension = $1;
		}
	my $haveImageExtension = IsImageExtensionNoPeriod($fileExtension);
	my $haveTextExtension  = IsTextExtensionNoPeriod($fileExtension);
	my $haveVideoExtension = IsVideoExtensionNoPeriod($fileExtension);

	# At this stage only video links in "standalone" HTML popups are handled, for which
	# $mainServerPort is undef.
	if ($haveVideoExtension && defined($mainServerPort))
		{
		return;
		}

	my $repString = '';

	my $repLength = length($extOriginal);
	if ($haveTextExtension)
		{
		GetTextFileRepGloss(
			$serverAddr,  $mainServerPort, $haveQuotation,
			$quoteChar,   $fileExtension,  $fullFilePath,
			$pathToCheck, $anchorWithNum,  \$repString,
			$shortenDisplayedLinkNames
		);

		}
	elsif ($haveImageExtension)
		{
		GetImageFileRepGloss(
			$serverAddr,       $mainServerPort, $haveQuotation,
			$quoteChar,        0,               $fullFilePath,
			$pathToCheck,      \$repString,     $inlineImages,
			$doNotCacheImages, $shortenDisplayedLinkNames
		);
		}
	elsif ($haveVideoExtension && LocationIsImageSubdirectory($fullFilePath, $contextDir))
		{
		GetVideoRepGloss(
			$serverAddr,  $mainServerPort, $haveQuotation,
			$quoteChar,   0,               $fullFilePath,
			$pathToCheck, \$repString,     $shortenDisplayedLinkNames
		);
		}
	else
		{
		return;
		}

	if ($haveQuotation)
		{
		$repLength += 2 * length($quoteChar);    # for the quotes
		}

	my $repStartPosition = $startPos;

	push @$repStrA,      $repString;
	push @$repLenA,      $repLength;
	push @$repStartPosA, $repStartPosition;
}

sub RememberDirMentionGloss {
	my (
		$extOriginal,   $dirFullPath,  $serverAddr, $mainServerPort,
		$haveQuotation, $quoteChar,    $startPos,   $repStrA,
		$repLenA,       $repStartPosA, $shortenDisplayedLinkNames
	) = @_;

	my $maxDisplayedLinkNameLength = ($shortenDisplayedLinkNames) ? 42 : 78;
	my $shortenedName = ShortenedLinkText($extOriginal, $quoteChar, $maxDisplayedLinkNameLength);

	my $displayedLinkName = $quoteChar . $shortenedName . $quoteChar;

	my $repString =
"<a href=\"\" onclick='openDirectory(&quot;$dirFullPath&quot;); return false;'>$displayedLinkName</a>";

	my $repLength        = length($displayedLinkName);
	my $repStartPosition = $startPos;
	push @$repStrA,      $repString;
	push @$repLenA,      $repLength;
	push @$repStartPosA, $repStartPosition;
}

# Get link for full file path $longestSourcePath.
sub GetTextFileRepGloss {
	my (
		$serverAddr,      $mainServerPort, $haveQuotation,
		$quoteChar,       $fileExtension,  $longestSourcePath,
		$properCasedPath, $anchorWithNum,  $repStringR,
		$shortenDisplayedLinkNames
	) = @_;

	my $editLink   = '';
	my $viewerPath = $longestSourcePath;
	my $editorPath = $viewerPath;

	# Encode the links and switch \ to /.
	$viewerPath =~ s!\\!/!g;
	$editorPath =~ s!\\!/!g;
	$viewerPath =~ s!%!%25!g;
	#$editorPath =~ s!%!%25!g; # Don't know why this isn't wanted.
	$editorPath = lc(&HTML::Entities::encode($editorPath));
	$viewerPath = lc(&HTML::Entities::encode($viewerPath));

	my $displayedLinkName = $properCasedPath . $anchorWithNum;
	# In a ToDo item a full link can be too wide too often.
	# So shorten the displayed link name to just the file name with anchor.

	# $shortenDisplayedLinkNames 1 means we're in a small cramped space
	# (such as a ToDo item) and should shorten the displayed link name a lot.
	my $maxDisplayedLinkNameLength = ($shortenDisplayedLinkNames) ? 42 : 78;
	$displayedLinkName =
		ShortenedLinkText($displayedLinkName, $quoteChar, $maxDisplayedLinkNameLength);

	if ($haveQuotation)
		{
		$displayedLinkName = $quoteChar . $displayedLinkName . $quoteChar;
		}

	# For file links in gloss2html.pl glossed popups, put in a simple
	# /.file.txt link. $mainServerPort is not defined for this case.
	if (!defined($mainServerPort))
		{
		GetTextFileRepForStandaloneGloss($viewerPath, $displayedLinkName, $anchorWithNum,
			$repStringR);
		return;
		}
	my $host            = $serverAddr;
	my $port            = $mainServerPort;
	my $ViewerShortName = CVal('VIEWERSHORTNAME');

	my $AllowLocalEditing  = CVal('ALLOW_LOCAL_EDITING');
	my $AllowRemoteEditing = CVal('ALLOW_REMOTE_EDITING');
	# This is a cheat. If it fails, clicking on the pencil icon to edit will fail.
	my $allowEditing = ($AllowRemoteEditing || $AllowLocalEditing);

	if ($allowEditing)
		{
		$editLink =
			  "<a href='' class='canedit' onclick=\"editOpen('$editorPath'); return false;\">"
			. "<img class='edit_img' src='edit1.png' width='17' height='12'>" . '</a>';
		}


	my $viewerLink =
"<a href=\"http://$host:$port/$ViewerShortName/?href=$viewerPath$anchorWithNum\" title=\"$viewerPath$anchorWithNum\" onclick=\"openView(this.href, '$ViewerShortName'); return false;\"  target=\"_blank\">$displayedLinkName</a>";

	$$repStringR = "$viewerLink$editLink";
}

sub GetTextFileRepForStandaloneGloss {
	my ($viewerPath, $displayedLinkName, $anchorWithNum, $repStringR) = @_;

	# Extract just the file name from $viewerPath. Convert txt to html too.
	$viewerPath = FileNameFromPath($viewerPath);
	$viewerPath =~ s!\.txt!.html!i;

	$displayedLinkName =~ s!&amp;!\&!g;

	$$repStringR =
		  "<a href=XSQRX./$viewerPath$anchorWithNum"
		. "XSQRX target=_SQR__blank_SQR_>$displayedLinkName</a>";
	# $$repStringR =
	# 	"<a href=\"./$viewerPath$anchorWithNum\" target=\"_blank\">$displayedLinkName</a>";
}

# Get image link for full path $longestSourcePath. Optionally includes showhint() popup call
# and the little hummingbird images to suggest hovering.
# For standalone HTML gloss popups, $mainServerPort is undef: in this case,
# images are loaded fully into the HTML and displayed in place.
# If $doNotCacheImages == 2, we just put an <img src=... link.
sub GetImageFileRepGloss {
	my (
		$serverAddr,       $mainServerPort,           $haveQuotation,
		$quoteChar,        $usingCommonImageLocation, $longestSourcePath,
		$properCasedPath,  $repStringR,               $inlineImages,
		$doNotCacheImages, $shortenDisplayedLinkNames
	) = @_;

	if (!defined($mainServerPort) || $doNotCacheImages)
		{
		my $fullPath = $longestSourcePath;
		# TEST ONLY OUT
		###$fullPath =~ s!\\!/!g;
		###$fullPath =~ s!%!%25!g;
		###$fullPath =~ s!\+!\%2B!g;
		# TEST ONLY
		#print("Path: |$fullPath|\n");

		#$fullPath =~ s! !XXSPCEXX!g;
		GetOptionallyLoadedImageFileRep($serverAddr, $mainServerPort, $fullPath,
			$repStringR, $doNotCacheImages);
		return;
		}

	my $fullPath = $longestSourcePath;
	$fullPath =~ s!\\!/!g;
	$fullPath =~ s!%!%25!g;
	$fullPath =~ s!\+!\%2B!g;

	my $host              = $serverAddr;
	my $port              = $mainServerPort;
	my $ViewerShortName   = CVal('VIEWERSHORTNAME');
	my $imagePath         = "http://$host:$port/$ViewerShortName/$fullPath";
	my $displayedLinkName = $properCasedPath;
	# In a ToDo item a full link can be too wide too often.
	# So shorten the displayed link name to just the file name with anchor.
	# $inlineImages true means we're doing eg glossary definitions, where
	# we have lots of room. If it's false, we're doing Gloss in a ToDo
	# item, which is narrow.
	my $maxDisplayedLinkNameLength = ($shortenDisplayedLinkNames) ? 42 : 78;
	$displayedLinkName =
		ShortenedLinkText($displayedLinkName, $quoteChar, $maxDisplayedLinkNameLength);

	if ($haveQuotation)
		{
		$displayedLinkName = $quoteChar . $displayedLinkName . $quoteChar;
		}

	if ($inlineImages)
		{
		my $widthHeightStr = '';
		my ($width, $height) = imgsize($fullPath);
		if (defined($width) && $width > 0)
			{
			if ($width > 600)
				{
				my $scaleFactor = 600.0 / $width;
				$width  = 600;
				$height = $height * $scaleFactor;
				}

			$widthHeightStr = " width='$width' height='$height'";
			}

		$$repStringR = "<img src='$imagePath'$widthHeightStr>";
		}
	else
		{
		my $leftHoverImg = "<img src='http://$host:$port/hoverleft.png' width='17' height='12'>"
			;    # actual width='32' height='23'>";
		my $rightHoverImg = "<img src='http://$host:$port/hoverright.png' width='17' height='12'>";

		$$repStringR =
"<a href=\"http://$host:$port/$ViewerShortName/?href=$fullPath\" onclick=\"openView(this.href, '$ViewerShortName'); return false;\"  target=\"_blank\" onmouseover=\"showhint('<img src=&quot;$imagePath&quot;>', this, event, '600px', true);\">$leftHoverImg$displayedLinkName$rightHoverImg</a>";
		}
}

# Only standalone HTML popups are handled at the moment.
sub GetVideoRepGloss {
	my (
		$serverAddr,      $mainServerPort,           $haveQuotation,
		$quoteChar,       $usingCommonImageLocation, $longestSourcePath,
		$properCasedPath, $repStringR,               $shortenDisplayedLinkNames
	) = @_;

	my $fullPath = $longestSourcePath;
	# Change from video extension to .html to call the HTML stub file.
	$fullPath =~ s!\.\w+$!.html!;
	$fullPath =~ s!\\!/!g;
	#$fullPath =~ s!%!%25!g;
	$fullPath =~ s!\+!\%2B!g;
	my $htmlFileName = FileNameFromPath($fullPath);

	my $displayedLinkName = $properCasedPath;
	# In a ToDo item a full link can be too wide too often.
	my $maxDisplayedLinkNameLength = ($shortenDisplayedLinkNames) ? 42 : 78;
	$displayedLinkName =
		ShortenedLinkText($displayedLinkName, $quoteChar, $maxDisplayedLinkNameLength);

	$$repStringR = "<a href='./images/$htmlFileName' target='_blank'>$displayedLinkName</a>";
}

#
sub GetOptionallyLoadedImageFileRep {
	my ($serverAddr, $mainServerPort, $sourcePath, $repStringR, $doNotCacheImages) = @_;

	if ($doNotCacheImages == 2)
		{
		# This is for the Viewer.
		# We need to request loading the image from an IntraMine service, attempting
		# to load directly from disk produces "Not allowed to load local resource".
		# We use main server for the moment.
		# $serverAddr,       $mainServerPort
		my $serverLoadPath = "http://$serverAddr:$mainServerPort/$sourcePath";
		#$serverLoadPath = uri_escape_utf8($serverLoadPath);
		$$repStringR = "<img src='$serverLoadPath'>";
		# TEST ONLY
		# if (index($sourcePath, "animage.png") > 0)
		# 	{
		# 	AppendToTextFileWide("C:/perlprogs/Intramine/temp/imagelinks2.txt",
		# 		$$repStringR . "\n");
		# 	}
		#AppendToTextFileWide("C:/perlprogs/Intramine/temp/imagelinks.txt", $$repStringR . "\n");
		}
	else
		{
		my $bin64Img = '';
		ImageLink($sourcePath, "", \$bin64Img, undef, undef, $doNotCacheImages);
		$$repStringR = $bin64Img;
		}
}

# Replacements of file/url mentions with links are done straight in the text.
# Do all reps in reverse order for text, so as to not throw off positions.
sub DoTextRepsGloss {
	my ($numReps, $repStrA, $repLenA, $repStartPosA, $txtR) = @_;
	my $line = $$txtR;

	for (my $i = $numReps - 1 ; $i >= 0 ; --$i)
		{
		if ($repLenA->[$i] > 0)
			{
			# substr($line, $pos, $srcLen, $repString);
			substr($line, $repStartPosA->[$i], $repLenA->[$i], $repStrA->[$i]);
			}
		}

	$$txtR = $line;
}

# Truncate displayed link text.
# Set $truncLimit to about 42 for ToDo item links, 78 for other links.
sub ShortenedLinkText {
	my ($text, $quoteChar, $truncLimit) = @_;
	my $quoteLen = length($quoteChar);
	if ($quoteLen > 0)
		{
		$truncLimit += 2 * length($quoteChar);
		$truncLimit -= 2;
		}

	my $totalLen = length($text);
	if ($totalLen <= $truncLimit)
		{
		return ($text);
		}

	my $result = '';

	my $filename      = FileNameFromPath($text);
	my $namelen       = length($filename);
	my $directoryPart = substr($text, 0, $totalLen - $namelen);

	# Truncate directory part first.
	# Remove entire directory names.
	$directoryPart =~ s!\\!/!g;
	my @dirList = split(/\//, $directoryPart);
	my $numDirs = @dirList;
	my $dirlen  = length($directoryPart) + $numDirs;
	my $dirNum  = 0;
	while ($namelen + $dirlen > $truncLimit && ++$dirNum < $numDirs)
		{
		my $dirRemoved = $dirList[$dirNum];
		my $oneDirLen  = length($dirList[$dirNum]) + 3;
		$dirList[$dirNum] = '.';
		$dirlen -= $oneDirLen;    # deduct one for the '.'
		}

	# If still too long, remove all dirs before continuing.
	if ($namelen + $dirlen > $truncLimit)
		{
		@dirList = ();
		$dirlen  = 0;
		if ($namelen > $truncLimit)
			{
			my $offset = $namelen - $truncLimit;
			$result = substr($filename, $offset);
			}
		else
			{
			$result = $filename;
			}

		}
	else
		{
		if ($numDirs)
			{
			my $shortenedDirList = '';
			my $ellpsisInserted  = 0;
			for (my $i = 0 ; $i < $numDirs ; ++$i)
				{
				if ($dirList[$i] eq '.')
					{
					if ($ellpsisInserted)
						{
						;
						}
					else
						{
						$shortenedDirList .= '…/';
						$ellpsisInserted = 1;
						}
					}
				else
					{
					$shortenedDirList .= "$dirList[$i]/";
					}
				}
			if ($shortenedDirList ne '')
				{
				# Perhaps still too long?
				my $newDirPathLen  = length($shortenedDirList);
				my $newFilenameLen = length($filename);
				my $excess         = ($newDirPathLen + $newFilenameLen) - $truncLimit;
				if ($excess > 0)
					{
					if ($newDirPathLen > $excess + 4)
						{
						++$excess;    # To compensate for the '/' added back.
						$shortenedDirList = substr($shortenedDirList, 0, $newDirPathLen - $excess);
						$shortenedDirList .= '/';
						}
					else
						{
						$shortenedDirList = '';
						$excess           = $newFilenameLen - $truncLimit;
						if ($excess > 0)
							{
							$filename = substr($filename, $excess);
							}
						}
					}

				$result = $shortenedDirList . $filename;
				}
			else
				{
				$result = $filename;
				}
			}
		else
			{
			$result = $filename;
			}
		}

	return ($result);
}

# Older version, not used.
# Truncate displayed link text.
# Set $truncLimit to about 28 for ToDo item links.
sub xShortenedLinkText {
	my ($text, $quoteChar, $truncLimit) = @_;
	my $quoteLen = length($quoteChar);
	if ($quoteLen > 0)
		{
		$truncLimit += 2 * length($quoteChar);
		$truncLimit -= 2;
		}

	my $totalLen = length($text);
	if ($totalLen <= $truncLimit)
		{
		return ($text);
		}

	my $result = '';

	my $filename      = FileNameFromPath($text);
	my $namelen       = length($filename);
	my $directoryPart = substr($text, 0, $namelen);
	my $dirlen        = length($filename);

	# Truncate directory part first.
	# Remove entire directory names.
	$directoryPart =~ s!\\!/!g;
	my @dirList = split(/\//, $directoryPart);
	print("original dir list: @dirList\n");
	my $numDirs = @dirList;
	my $dirNum  = 1;
	while ($namelen + $dirlen > $truncLimit && ++$dirNum < $numDirs)
		{
		my $oneDirLen = length($dirList[$dirNum]);
		$dirList[$dirNum] = '…';
		$dirlen -= $oneDirLen + 1;
		}

	# If still too long, remove all dirs before continuing.
	if ($namelen + $dirlen > $truncLimit)
		{
		@dirList = ();
		$dirlen  = 0;
		if ($namelen > $truncLimit)
			{
			my $offset = $namelen - $truncLimit;
			$result = substr($filename, $offset);
			}
		else
			{
			$result = $filename;
			}

		}
	else
		{
		if ($numDirs)
			{
			$result = join("/", @dirList) . '/' . $filename;
			}
		else
			{
			$result = $filename;
			}
		}

	return ($result);

	# Older simple approach, just chop off the left of the file name.
	# if ($namelen > $truncLimit)
	# 	{
	# 	my $offset = $namelen - $truncLimit;
	# 	$filename = substr($filename, $offset);
	# 	}
	# return ($filename);
}

# "<img src=\"data:image/png;base64,$enc64\" (optional width height) />";
sub ImageLinkQuoted {
	my ($fileName, $contextDir, $linkR, $width, $height) = @_;
	$width  ||= '';
	$height ||= '';
	$$linkR = '';
	my $enc64 = '';
	ImageBase64($fileName, $contextDir, \$enc64);


	if ($enc64 ne '')
		{
		$width  = " width='$width'"   unless ($width eq '');
		$height = " height='$height'" unless ($height eq '');
		my $imgType = 'png';
		if ($fileName =~ m!\.(jpg|jpeg)$!i)
			{
			$imgType = 'jpeg';
			}
		elsif ($fileName =~ m!\.gif$!i)
			{
			$imgType = 'gif';
			}
		elsif ($fileName =~ m!\.webp$!i)
			{
			$imgType = 'webp';
			}
		$$linkR = "<img src=&quot;data:image/$imgType;base64,$enc64&quot;$width$height  />";
		}
	else
		{
		print("Warning, could not retrieve image |$fileName|\n");
		}
}

# "<img src=\"data:image/png;base64,$enc64\" (optional width height) />";
# This simpler variant of ImageLinkQuoted() is used for 'hoverleft.png' and 'hoverright.png' above.
sub ImageLink {
	my ($fileName, $contextDir, $linkR, $width, $height, $doNotCacheImages) = @_;
	$width  ||= '';
	$height ||= '';
	$$linkR = '';
	my $enc64 = '';
	ImageBase64($fileName, $contextDir, \$enc64);

	if ($enc64 ne '')
		{
		$width  = " width='$width'"   unless ($width eq '');
		$height = " height='$height'" unless ($height eq '');
		my $imgType = 'png';
		if ($fileName =~ m!\.(jpg|jpeg)$!i)
			{
			$imgType = 'jpeg';
			}
		elsif ($fileName =~ m!\.gif$!i)
			{
			$imgType = 'gif';
			}
		#$result = "<img src=\"data:image/$imgType;base64,$enc64\"$width$height  />";

		# Cache images at bottom of HTML file as JavaScript Map entries, just
		# put the map key for the image here. Unless caching is not wanted,
		# in which case put the whole image.
		if ($doNotCacheImages)
			{
			$$linkR = "<img src=\"data:image/$imgType;base64,$enc64\"$width$height  />";
			}
		else
			{
			my $imageKey = KeyForCachedImage($fileName, $enc64);
			$$linkR = "<img src=\"data:image/$imgType;base64,$imageKey\"$width$height  />";
			}
		}
	else
		{
		print("Warning, could not retrieve image |$fileName|\n");
		}
}

# Load and return the base 64 contents of an image, for inlining.
sub ImageBase64 {
	my ($fileName, $contextDir, $encContentsR) = @_;
	$$encContentsR = '';

	my $filePath = '';

	if (FileOrDirExistsWide($fileName) == 1)
		{
		$filePath = $fileName;
		}
	elsif (FileOrDirExistsWide($IMAGESDIR . $fileName) == 1)
		{
		$filePath = $IMAGESDIR . $fileName;
		}
	elsif ($COMMONIMAGESDIR ne '' && FileOrDirExistsWide($COMMONIMAGESDIR . $fileName) == 1)
		{
		$filePath = $COMMONIMAGESDIR . $fileName;
		}
	elsif (FileOrDirExistsWide($contextDir . $fileName) == 1)
		{
		$filePath = $contextDir . $fileName;
		}
	elsif (FileOrDirExistsWide($contextDir . 'images/' . $fileName) == 1)
		{
		$filePath = $contextDir . 'images/' . $fileName;
		}

	$$encContentsR = encode_base64(ReadBinFileWide($filePath));
}

sub KeyForCachedImage {
	my ($fileName, $enc64) = @_;
	my $imageKey = (defined($KeyForImagePath{$fileName})) ? $KeyForImagePath{$fileName} : '';
	if ($imageKey eq '')    # First time see, cache the image in JS and make key
		{
		my $paddedImageCounterStr = paddedImageCounterString($ImageCounter);
		++$ImageCounter;
		$imageKey = $ImageKeyBase . $paddedImageCounterStr;

		$enc64 =~ s!\n!!g;    # JS doesn't like \n inside the image string

		# Eg |imageCache.set('__img__cache__00007', 'ENC64 binary stuff');|
		$ImageCache .= "imageCache.set('" . $imageKey . "', '" . $enc64 . "');\n";
		}

	return ($imageKey);
}

sub paddedImageCounterString {
	my ($imageCounter) = @_;
	return (sprintf("%05d", $imageCounter));
}

#use ExportAbove;
return 1;
