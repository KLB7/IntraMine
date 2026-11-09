# preserve_sups.pm: tokenize and restore <sup>...</sup>.

# perl -c C:/perlprogs/IntraMine/libs/preserve_sups.pm

package preserve_sups;
require Exporter;
use Exporter qw(import);

use strict;
use warnings;
#use Carp qw(cluck longmess shortmess); # when the going gets tough...
use utf8;

# The goal: temporarily remove <sup>...</sup> elements,
# replacing them with tokens, and then restore the sup
# elements later.
# For use in PutInReferences() just above.
# I'm not entirely sure why this works, but skipping
# sups in PutInReferences() cures a problem
# where autoLinks.js#StringReplacer couldn't restore
# the sups in its restoreMatches().
my @repStrSups;
my @repLenSups;
my @repStartPosSups;
my %supMap;

# Pull sup and cite elements into a hash keyed by unique tokens
# (TOKENATOR_N where N is digits).
# Replace sup/cite with the tokens in the original line.
sub PreserveSups {
	my ($txtR)  = @_;
	my $line    = $$txtR;
	my $didASub = 0;
	my $counter = 0;

	while ($line =~ m!(<sup( |>).+?</sup>|<cite>.+?</cite>)!g)
		{
		if (!$didASub)
			{
			@repStrSups      = ();
			@repLenSups      = ();
			@repStartPosSups = ();
			%supMap          = ();
			}
		my $nextToken = '__TOKENATOR_' . $counter++;
		$supMap{$nextToken} = $1;
		my $repLength        = $+[0] - $-[0];
		my $repStartPosition = $-[0];
		push @repStrSups,      $nextToken;
		push @repLenSups,      $repLength;
		push @repStartPosSups, $repStartPosition;
		$didASub = 1;
		}

	if ($didASub)
		{
		my $numReps = @repStrSups;
		if ($numReps)
			{
			for (my $i = $numReps - 1 ; $i >= 0 ; --$i)
				{

				substr($line, $repStartPosSups[$i], $repLenSups[$i], $repStrSups[$i]);
				}
			$$txtR = $line;
			}
		}

	return ($didASub);
}

# Look for tokens () in $$txtR, replace with sup/cite elements
# captured in %supMap in PreserveSups above.
#
sub RestoreSups {
	my ($txtR) = @_;
	my $numReps = @repStrSups;
	if (!$numReps)
		{
		return;
		}
	my $line = $$txtR;
	@repLenSups      = ();
	@repStartPosSups = ();
	while ($line =~ m!(__TOKENATOR_\d+)!g)
		{
		my $repLength        = $+[0] - $-[0];
		my $repStartPosition = $-[0];
		push @repLenSups,      $repLength;
		push @repStartPosSups, $repStartPosition;
		}

	for (my $i = $numReps - 1 ; $i >= 0 ; --$i)
		{
		my $nextToken = substr($line, $repStartPosSups[$i], $repLenSups[$i]);
		my $rep       = $supMap{$nextToken};
		substr($line, $repStartPosSups[$i], $repLenSups[$i], $rep);
		}
	$$txtR = $line;

}


use ExportAbove;
return 1;
