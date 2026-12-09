package FAIR::Network::Run;

use strict;
use warnings;
use FAIR::Network::Compare;
use FAIR::Network::Help;
use FAIR::Network::Overlay;
use FAIR::Network::Profile;
use Type::Params qw(signature);

use FAIR::Types qw(CliArguments);

our $VERSION = '0.0.1';

my $new_check = signature(method => 1, positional => [CliArguments]);

sub new {
    my @arguments = @_;
    my ($self, $message) = $new_check ->(@arguments);

    if (!@{$message}) {
        return FAIR::Network::Help -> new([]);
    }

    for my $item (@{$message}) {
        if ($item eq '--help') {
            return FAIR::Network::Help -> new([]);
        }
        if ($item eq '--overlay') {
            return FAIR::Network::Overlay -> new($message);
        }
    }

    for my $item (@{$message}) {
        if ($item eq '--compare-with') {
            return FAIR::Network::Compare -> new($message);
        }
    }

    return FAIR::Network::Profile -> new($message);
}

1;
