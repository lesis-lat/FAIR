#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use Carp    qw(croak);
use English qw(-no_match_vars);
use File::Spec;
use HTTP::Tiny;
use JSON::PP qw(decode_json encode_json);
use Readonly;
use Test::Exception;
use Test::More;

use FAIR::API qw(load_api_keys fetch_profile extract_profile fetch_posts);
use FAIR::Test::Directory;
use FAIR::Test::Output;

our $VERSION = '0.1.0';

Readonly my $STATUS_OK           => 200;
Readonly my $STATUS_UNAUTHORIZED => 401;
Readonly my $STATUS_RETRY        => 599;
Readonly my $FOLLOWERS           => 120;
Readonly my $FOLLOWING           => 80;
Readonly my $POSTS               => 7;
Readonly my $LIKES               => 9;
Readonly my $MANY_POSTS          => 5;
Readonly my $DEFAULT_LIMIT       => 3;
Readonly my $ATTEMPTS            => 3;
Readonly my $SECOND_DELAY        => 2;

plan tests => 16;

my $workspace = FAIR::Test::Directory -> new();
my @requests;
my @responses;
my @delays;

sub write_file {
    my ($name, @lines) = @_;

    my $path = File::Spec -> catfile($workspace, $name);
    open my $handle, '>', $path or croak "cannot write $path: $OS_ERROR";
    print {$handle} @lines;
    close $handle or croak "cannot close $path: $OS_ERROR";
    return $path;
}

sub reply {
    my ($payload) = @_;

    return {
        success => 1,
        status  => $STATUS_OK,
        content => encode_json($payload),
    };
}

sub failure {
    my ($status, $reason) = @_;

    return {success => 0, status => $status, reason => $reason};
}

sub with_apify {
    my ($replies, $work) = @_;

    @requests  = ();
    @responses = @{$replies};
    @delays    = ();

    no warnings 'once';
    local *HTTP::Tiny::post = sub {
        my ($http, $url, $options) = @_;

        push @requests,
          {
            url   => $url,
            agent => $http -> agent,
            body  => decode_json($options -> {content}),
          };
        return shift @responses;
    };
    local *FAIR::API::sleep = sub {
        my ($seconds) = @_;

        push @delays, $seconds;
        return $seconds;
    };

    return FAIR::Test::Output -> capture($work);
}

subtest 'the keys file must exist' => sub {
    plan tests => 3;

    throws_ok { load_api_keys() } qr/API\skeys\sfile\snot\sfound/xms,
      'no path means no keys';
    throws_ok { load_api_keys(File::Spec -> catfile($workspace, 'none')) }
    qr/API\skeys\sfile\snot\sfound/xms, 'a missing file means no keys';
    throws_ok { load_api_keys([]) }
    qr/did\snot\spass\stype\sconstraint/xms, 'the path must be a string';
};

subtest 'the keys file accepts raw and named tokens' => sub {
    plan tests => 1;

    my $path = write_file(
        'keys.env',
        "# a comment line\n",
        "\n",
        "   \n",
        "  raw_token_one  \n",
        "APIFY_TOKEN=named_value\n",
        "export SECOND_TOKEN=\"quoted value\"\n",
        "'single'\n",
        "EMPTY_TOKEN=\n",
        "ends_with_padding==\n",
    );

    is_deeply(
        load_api_keys($path),
        [
            'raw_token_one', 'named_value',
            'quoted value',  'single',
            'ends_with_padding==',
        ],
        'every token is read, named ones by their value'
    );
};

subtest 'a keys file without a token is refused' => sub {
    plan tests => 1;

    my $path = write_file('empty.env', "# nothing here\n", "\n");

    throws_ok { load_api_keys($path) } qr/No\sAPI\skeys\sfound/xms,
      'a file with only comments has no keys';
};

subtest 'a profile is fetched through the scraper actor' => sub {
    plan tests => 6;

    my $run = with_apify(
        [reply([{username => 'alice'}, {username => 'other'}])],
        sub { return fetch_profile('alice', 'to ken/1') }
    );

    is_deeply(
        $run -> {result},
        [{username => 'alice'}],
        'the first item is the profile'
    );
    is(scalar @requests, 1, 'one request was made');
    like(
        $requests[0]{url},
        qr{/acts/apify~instagram-scraper/run-sync-get-dataset-items}xms,
        'the actor id is made safe for the path'
    );
    like($requests[0]{url}, qr{token=to%20ken%2F1\z}xms,
        'the token is escaped');
    is_deeply(
        $requests[0]{body},
        {
            directUrls  => ['https://www.instagram.com/alice/'],
            resultsType => 'details',
        },
        'the profile url is requested'
    );
    is($requests[0]{agent}, 'FAIR-Perl/1.0', 'the client names itself');
};

subtest 'the dataset may be wrapped or missing' => sub {
    plan tests => 4;

    my $run = with_apify(
        [reply({data => [{username => 'bob'}]})],
        sub { return fetch_profile('bob', 'key') }
    );
    is_deeply(
        $run -> {result},
        [{username => 'bob'}],
        'a wrapped dataset is unwrapped'
    );

    $run = with_apify([reply({data => 'nothing'})],
        sub { return scalar fetch_profile('bob', 'key') });
    is_deeply($run -> {result}, [undef], 'a wrapper without items is empty');

    $run = with_apify([reply('just text')],
        sub { return scalar fetch_profile('bob', 'key') });
    is_deeply($run -> {result}, [undef], 'a bare value holds no items');

    $run = with_apify([reply([])],
        sub { return scalar fetch_profile('bob', 'key') });
    is_deeply($run -> {result}, [undef], 'an empty dataset has no profile');
};

subtest 'a failed call is reported' => sub {
    plan tests => 3;

    my $run = with_apify(
        [failure($STATUS_UNAUTHORIZED, 'Unauthorized')],
        sub { return fetch_profile('alice', 'key') }
    );

    is(
        $run -> {error},
        "Apify actor call failed: 401 Unauthorized\n",
        'the status and reason are shown'
    );
    is(scalar @requests, 1, 'a refusal is not retried');
    is_deeply(\@delays, [], 'nothing waited');
};

subtest 'an unreadable answer is reported' => sub {
    plan tests => 1;

    my $run = with_apify(
        [{success => 1, content => 'not json'}],
        sub { return fetch_profile('alice', 'key') }
    );

    like(
        $run -> {error},
        qr/Apify\sresponse\sdecode\sfailed/xms,
        'the decode error is explained'
    );
};

subtest 'a missing token is refused before any call' => sub {
    plan tests => 3;

    my $run = with_apify([], sub { return fetch_profile('alice', q{}) });

    is($run -> {error},  "Missing API token\n", 'an empty token is refused');
    is(scalar @requests, 0,                     'nothing was sent');

    throws_ok { fetch_profile(q{alice}) }
    qr/Wrong\snumber\sof\sparameters/xms, 'an absent token is refused';
};

subtest 'a busy actor is retried with a growing delay' => sub {
    plan tests => 4;

    my $run = with_apify(
        [failure($STATUS_RETRY, 'Busy'), reply([{username => 'alice'}])],
        sub { return fetch_profile('alice', 'key') });

    is_deeply(
        $run -> {result},
        [{username => 'alice'}],
        'the second attempt answered'
    );
    is_deeply(\@delays, [1], 'one pause was taken');
    like(
        $run -> {output},
        qr/\[WARN\]\sApify\sreturned\sstatus\s599,\sretrying\sin\s1/xms,
        'the retry is announced'
    );

    $run = with_apify(
        [map { failure($STATUS_RETRY, 'Busy') } 1 .. $ATTEMPTS],
        sub { return fetch_profile('alice', 'key') }
    );
    is_deeply(\@delays, [1, $SECOND_DELAY], 'the pause doubles each time');
};

subtest 'the retries stop' => sub {
    plan tests => 4;

    my $run =
      with_apify([map { failure($STATUS_RETRY, 'Busy') } 1 .. $ATTEMPTS + 1],
        sub { return fetch_profile('alice', 'key') });

    is(scalar @requests, $ATTEMPTS, 'three attempts at most');
    is(
        $run -> {error},
        "Apify actor call failed: 599 Busy\n",
        'the last failure is reported'
    );

    $run = with_apify(
        [failure($STATUS_RETRY, 'Busy'), reply([])],
        sub {
            no warnings 'once';
            local *FAIR::API::sleep = sub { return };
            return fetch_profile('alice', 'key');
        }
    );
    is(scalar @requests, 1, 'an interrupted pause stops the retries');
    like($run -> {error}, qr/599\sBusy/xms, 'the failure is reported');
};

subtest 'an answer without a status is not retried' => sub {
    plan tests => 2;

    my @warnings;
    local $SIG{__WARN__} = sub {
        my ($warning) = @_;

        push @warnings, $warning;
        return;
    };
    my $run = with_apify(
        [{success => 0, reason => 'Broken'}],
        sub { return fetch_profile('alice', 'key') }
    );

    is(scalar @requests, 1, 'one attempt only');
    like($run -> {error}, qr/failed:\s+Broken/xms, 'the reason is shown');
};

subtest 'a profile is reduced to the fields the graph needs' => sub {
    plan tests => 4;

    is(extract_profile(),      undef, 'no data means no profile');
    is(extract_profile(undef), undef, 'undefined data means no profile');
    is_deeply(
        extract_profile(
            {
                fullName       => 'Alice A',
                username       => 'alice',
                biography      => 'hi',
                private        => 1,
                followersCount => $FOLLOWERS,
                followsCount   => $FOLLOWING,
                postsCount     => $POSTS,
            }
        ),
        {
            full_name    => 'Alice A',
            username     => 'alice',
            biography    => 'hi',
            account_type => 'Private',
            followers    => $FOLLOWERS,
            following    => $FOLLOWING,
            posts        => $POSTS,
        },
        'a private profile keeps its counters'
    );
    is_deeply(
        extract_profile({}),
        {
            full_name    => q{},
            username     => q{},
            biography    => q{},
            account_type => 'Public',
            followers    => 0,
            following    => 0,
            posts        => 0,
        },
        'missing fields get neutral values'
    );
};

subtest 'posts carry their relations' => sub {
    plan tests => 3;

    my $post = {
        id             => 'p1',
        timestamp      => '2024-01-01T10:00:00.000Z',
        locationName   => 'Porto',
        mentions       => ['carol'],
        taggedUsers    => [{username => 'dave'}, {}],
        likesCount     => $LIKES,
        latestComments => [
            {ownerUsername => 'erin'},
            {ownerUsername => 'bob'},
            {ownerUsername => 'erin'},
            {ownerUsername => q{}},
            {},
        ],
    };
    my $run = with_apify([reply([$post, {}])],
        sub { return fetch_posts('alice', 'key') });

    is_deeply(
        $run -> {result}[0],
        [
            {
                post_id      => 'p1',
                date         => '2024-01-01T10:00:00.000Z',
                location     => 'Porto',
                mentions     => ['carol'],
                tagged_users => ['dave', q{}],
                commenters   => ['bob',  'erin'],
                likes        => $LIKES,
                comments     => $MANY_POSTS,
            },
            {
                post_id      => q{},
                date         => q{},
                location     => q{},
                mentions     => [],
                tagged_users => [],
                commenters   => [],
                likes        => 0,
                comments     => 0,
            },
        ],
        'every field is mapped and commenters are unique'
    );
    is_deeply(
        $requests[0]{body},
        {username => ['alice'], resultsLimit => $DEFAULT_LIMIT},
        'the default limit is three posts'
    );
    like(
        $requests[0]{url},
        qr{/acts/nH2AHrwxeTRJoN5hX/}xms,
        'the posts actor is used'
    );
};

subtest 'the post limit is honoured' => sub {
    plan tests => 2;

    my $run = with_apify(
        [reply([map { {id => "p$_"} } 1 .. $MANY_POSTS])],
        sub { return fetch_posts('alice', 'key', 2) }
    );

    is(scalar @{$run -> {result}[0]},    2, 'only two posts are kept');
    is($requests[0]{body}{resultsLimit}, 2, 'only two posts are asked for');
};

subtest 'zero values from the API are kept' => sub {
    plan tests => 2;

    is_deeply(
        [
            @{
                extract_profile(
                    {fullName => '0', username => '0', biography => '0'}
                )
            }{qw(full_name username biography)}
        ],
        ['0', '0', '0'],
        'a profile field holding zero is not blanked'
    );

    my $run = with_apify(
        [
            reply(
                [
                    {
                        id           => 0,
                        timestamp    => '0',
                        locationName => '0',
                        taggedUsers  => [{username => '0'}],
                    }
                ]
            )
        ],
        sub { return fetch_posts('alice', 'key') }
    );
    is_deeply(
        [@{$run -> {result}[0][0]}{qw(post_id date location tagged_users)}],
        [0, '0', '0', ['0']],
        'a post field holding zero is not blanked'
    );
};

subtest 'the API helpers reject arguments of the wrong shape' => sub {
    plan tests => 3;

    throws_ok { fetch_profile(q{}, 'key') }
    qr/did\snot\spass\stype\sconstraint/xms, 'a username is required';
    throws_ok { fetch_posts('alice', 'key', 'many') }
    qr/did\snot\spass\stype\sconstraint/xms, 'the limit must be a number';
    throws_ok { extract_profile('alice') }
    qr/did\snot\spass\stype\sconstraint/xms,
      'the profile data must be a hash';
};
