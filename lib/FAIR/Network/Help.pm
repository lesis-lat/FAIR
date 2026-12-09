package FAIR::Network::Help;

use strict;
use warnings;
use Readonly;
use Type::Params qw(signature);

use FAIR::Types qw(CliArguments);

our $VERSION = '0.0.1';

Readonly my $HELP_COMMAND_WIDTH => 32;

my $new_check = signature(method => 1, positional => [CliArguments]);

sub new {
    my @arguments = @_;
    my ($self, $message) = $new_check ->(@arguments);
    return join "\n",
      q{},
      'Core Commands',
      '=============',
      sprintf('  %-*s %s', $HELP_COMMAND_WIDTH, 'Command', 'Description'),
      sprintf('  %-*s %s', $HELP_COMMAND_WIDTH, '-------', '-----------'),
      sprintf('  %-*s %s',
        $HELP_COMMAND_WIDTH,
        '--username <handle>',
        'Analyze one Instagram profile'),
      sprintf('  %-*s %s',
        $HELP_COMMAND_WIDTH,
        '--compare-with <handle>',
        'Analyze more profiles and overlay them (repeatable)'),
      sprintf('  %-*s %s',
        $HELP_COMMAND_WIDTH,
        '--overlay <handle|all>',
        'Overlay saved analyses, no API calls (repeatable)'),
      sprintf('  %-*s %s',
        $HELP_COMMAND_WIDTH,
        '--depth <number>',
        'Set recursion depth'),
      sprintf('  %-*s %s',
        $HELP_COMMAND_WIDTH,
        '--posts <number>',
        'Set fetched posts per profile'),
      sprintf('  %-*s %s',
        $HELP_COMMAND_WIDTH, '--suspicious-calc',
        'Calculate suspiciousness scores'),
      sprintf('  %-*s %s',
        $HELP_COMMAND_WIDTH, '--no-cache',
        'Ignore local cache and fetch again'),
      sprintf('  %-*s %s',
        $HELP_COMMAND_WIDTH,
        '--profile-ttl-hours <number>',
        'Refetch cached profiles older than N hours'),
      sprintf('  %-*s %s',
        $HELP_COMMAND_WIDTH,
        '--posts-ttl-hours <number>',
        'Refetch cached posts older than N hours'),
      sprintf('  %-*s %s',
        $HELP_COMMAND_WIDTH, '--help', 'Show this help message'),
      q{},
      'Examples',
      '========',
      'perl fair.pl --username example_user --depth 2 --posts 3',
      'perl fair.pl --username profile_a --compare-with profile_b',
      'perl fair.pl --overlay profile_a --overlay profile_b --overlay profile_c',
      'perl fair.pl --overlay profile_a,profile_b,profile_c',
      'perl fair.pl --overlay all',
      q{};
}

1;
