package FAIR::Test::Apify;

use strict;
use warnings;

use JSON::PP qw(decode_json encode_json);
use Readonly;

our $VERSION = '0.0.1';

Readonly my $STATUS_OK       => 200;
Readonly my $PROFILE_PATTERN => qr{instagram[.]com/([^/]+)/}xms;

sub responder {
    my ($self, %options) = @_;

    my $profiles = $options{profiles} || {};
    my $posts    = $options{posts}    || {};
    my $requests = $options{requests} || [];

    return sub {
        my ($http, $url, $request) = @_;

        my $body = decode_json($request -> {content});
        push @{$requests}, {url => $url, body => $body};

        my $items = [];
        if ($body -> {directUrls}) {
            my ($username) = $body -> {directUrls}[0] =~ $PROFILE_PATTERN;
            if ($profiles -> {$username}) {
                $items = [$profiles -> {$username}];
            }
        }
        if ($body -> {username}) {
            $items = $posts -> {$body -> {username}[0]} || [];
        }

        return {
            success => 1,
            status  => $STATUS_OK,
            content => encode_json($items),
        };
    };
}

1;
