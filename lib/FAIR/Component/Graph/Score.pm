package FAIR::Component::Graph::Score;

use strict;
use warnings;
use Getopt::Long qw(GetOptionsFromArray);

use FAIR::Cache  qw(load_cache load_graph save_cache save_graph);
use FAIR::Graph  qw(compute_suspicious_scores);
use Type::Params qw(signature);

use FAIR::Types qw(CliArguments);

our $VERSION = '0.0.2';

my $new_check = signature(method => 1, positional => [CliArguments]);

sub new {
    my @arguments = @_;
    my ($self, $message) = $new_check ->(@arguments);
    my ($cache_path, $graph_path, @usernames);

    GetOptionsFromArray(
        $message,
        'cache-path=s' => \$cache_path,
        'graph-path=s' => \$graph_path,
        'username=s'   => \@usernames,
    );

    if (!defined $cache_path || $cache_path eq q{}) {
        return 0;
    }
    if (!defined $graph_path || $graph_path eq q{}) {
        return 0;
    }

    my @valid_usernames = grep { $_ ne q{} } @usernames;
    if (!@valid_usernames) {
        return 0;
    }

    my $cache = load_cache($cache_path);
    my $graph = load_graph($graph_path);

    for my $username (@valid_usernames) {
        compute_suspicious_scores($cache, $graph, $username);
    }

    save_cache($cache_path, $cache);
    save_graph($graph_path, $graph);
    return 1;
}

1;
