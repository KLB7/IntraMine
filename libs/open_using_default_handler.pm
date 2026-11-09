# open_using_default_handler.pm: ask Windows to open a file using
# its default handler, based on extension.


package open_using_default_handler;
require Exporter;
use Exporter qw(import);

use strict;
use warnings;
use utf8;

# $path should be a full path to a local file.
# The default handler for the file (based on extension)
# is called to open the file, and this sub returns immediately.
sub OpenUsingDefaultHandler {
	my ($path) = @_;
	if ($path eq '')
		{
		return ('nopath');
		}

	my $proc;
	my $status;
	my $safe_path = '"' . $path . '"';
	Win32::Process::Create($proc, $ENV{COMSPEC}, "/c $safe_path", 0, 0, ".")
		|| ($status = Win32::FormatMessage(Win32::GetLastError()));
	
	return ('OK');
}

use ExportAbove;
1;
