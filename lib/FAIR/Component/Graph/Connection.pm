package FAIR::Component::Graph::Connection;

use strict;
use warnings;
use Getopt::Long qw(GetOptionsFromArray);
use Readonly;

use FAIR::Cache  qw(load_graph);
use FAIR::Graph  qw(build_overlay_report);
use Type::Params qw(signature);

use FAIR::Types qw(CliArguments);

our $VERSION = '0.0.2';

Readonly my $MINIMUM_SEEDS => 2;

my $new_check = signature(method => 1, positional => [CliArguments]);

sub new {
    my @arguments = @_;
    my ($self, $message) = $new_check ->(@arguments);
    my ($graph_path, @seeds);

    GetOptionsFromArray(
        $message,
        'graph-path=s' => \$graph_path,
        'seed=s'       => \@seeds,
    );

    if (!defined $graph_path || $graph_path eq q{}) {
        return 0;
    }
    if (scalar @seeds < $MINIMUM_SEEDS) {
        return 0;
    }

    my $graph = load_graph($graph_path);
    return build_overlay_report($graph, \@seeds);
}

1;
