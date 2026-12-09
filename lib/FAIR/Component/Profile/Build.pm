package FAIR::Component::Profile::Build;

use strict;
use warnings;
use Getopt::Long qw(GetOptionsFromArray);
use Readonly;

use FAIR::API    qw(load_api_keys);
use FAIR::Cache  qw(load_cache save_cache save_graph new_graph);
use FAIR::Graph  qw(explore_users);
use FAIR::Handle qw(is_valid_handle);
use Type::Params qw(signature);

use FAIR::Types qw(CliArguments);

our $VERSION = '0.0.2';

Readonly my $DEFAULT_DEPTH => 2;
Readonly my $DEFAULT_POSTS => 3;

my $new_check = signature(method => 1, positional => [CliArguments]);

sub new {
    my @arguments = @_;
    my ($self, $message) = $new_check ->(@arguments);
    my (
        $cache_path,      $depth,             $graph_path,
        $keys_path,       $no_cache,          $posts,
        $posts_ttl_hours, $profile_ttl_hours, $username,
    );

    $depth = $DEFAULT_DEPTH;
    $posts = $DEFAULT_POSTS;

    GetOptionsFromArray(
        $message,
        'cache-path=s'        => \$cache_path,
        'depth=i'             => \$depth,
        'graph-path=s'        => \$graph_path,
        'keys-path=s'         => \$keys_path,
        'no-cache'            => \$no_cache,
        'posts=i'             => \$posts,
        'posts-ttl-hours=i'   => \$posts_ttl_hours,
        'profile-ttl-hours=i' => \$profile_ttl_hours,
        'username=s'          => \$username,
    );

    if (!defined $cache_path || $cache_path eq q{}) {
        return 0;
    }
    if (!defined $graph_path || $graph_path eq q{}) {
        return 0;
    }
    if (!defined $keys_path || $keys_path eq q{}) {
        return 0;
    }
    if (!is_valid_handle($username)) {
        return 0;
    }

    my $cache             = load_cache($cache_path);
    my $reuse_saved_cache = 1;
    if ($no_cache) {
        $cache             = {};
        $reuse_saved_cache = 0;
    }

    my $api_keys = load_api_keys($keys_path);
    my $graph    = new_graph(directed => 1);
    my %explored_users;

    explore_users(
        username          => $username,
        api_keys          => $api_keys,
        cache             => $cache,
        cache_path        => $cache_path,
        graph             => $graph,
        explored          => \%explored_users,
        max_depth         => $depth,
        posts_limit       => $posts,
        graph_path        => $graph_path,
        profile_ttl_hours => $profile_ttl_hours,
        posts_ttl_hours   => $posts_ttl_hours,
        reuse_saved_cache => $reuse_saved_cache,
    );

    save_cache($cache_path, $cache);
    save_graph($graph_path, $graph);

    return {
        cache_path => $cache_path,
        graph_path => $graph_path,
        username   => $username,
    };
}

1;
