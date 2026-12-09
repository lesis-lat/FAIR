package FAIR::Test::Output;

use strict;
use warnings;

use Carp    qw(croak);
use English qw(-no_match_vars);

our $VERSION = '0.0.1';

sub capture {
    my ($self, $work) = @_;

    my $output = q{};
    my $error  = q{};
    my @result;

    {
        local *STDOUT;    ## no critic (Variables::RequireInitializationForLocalVars)
        open STDOUT, '>', \$output or croak "cannot capture: $OS_ERROR";

        my $finished = eval {
            @result = $work ->();
            1;
        };
        if (!$finished) {
            $error = $EVAL_ERROR;
        }

        close STDOUT or croak "cannot release: $OS_ERROR";
    }

    return {result => \@result, error => $error, output => $output};
}

1;
