#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use Readonly;
use Test::Exception;
use Test::More;

use FAIR::Handle qw(is_valid_handle normalize_handle normalize_handle_list);

our $VERSION = '0.1.0';

Readonly my $AT => chr 64;

plan tests => 6;

subtest 'a handle loses its @ and spaces' => sub {
    plan tests => 3;

    is(normalize_handle($AT . 'alice') -> {handle},
        'alice', 'the @ is dropped');
    is(normalize_handle(q{  } . $AT . 'bob ') -> {handle},
        'bob', 'spaces are dropped');
    is(normalize_handle('carol.x_1') -> {handle},
        'carol.x_1', 'dots and underscores are kept');
};

subtest 'something that is not a handle is refused' => sub {
    plan tests => 2;

    like(
        normalize_handle('../etc') -> {error},
        qr/Invalid\sInstagram\shandle/xms,
        'a path is refused'
    );
    like(
        normalize_handle('a-vs-b') -> {error},
        qr/Invalid\sInstagram\shandle/xms,
        'a hyphen is refused'
    );
};

subtest 'a list is split, cleaned and deduplicated' => sub {
    plan tests => 2;

    is_deeply(
        normalize_handle_list('b, ' . $AT . 'c', $AT . 'b', q{}) -> {handles},
        ['b', 'c'],
        'commas, @ and repeats are handled'
    );
    ok(exists normalize_handle_list('ok,bad/one') -> {error},
        'one bad handle fails the list');
};

subtest 'nothing at all is an empty handle' => sub {
    plan tests => 4;

    is_deeply(normalize_handle(), {handle => q{}}, 'no argument is empty');
    is_deeply(
        normalize_handle(undef),
        {handle => q{}},
        'an undefined handle is empty'
    );
    is_deeply(
        normalize_handle(q{ } . $AT . q{  }),
        {handle => q{}},
        'a lone @ is empty'
    );
    is_deeply(
        normalize_handle_list(undef, 'dave', '0') -> {handles},
        ['dave', '0'],
        'an undefined entry is skipped, a zero is kept'
    );
};

subtest 'only plain strings can be handles' => sub {
    plan tests => 3;

    is(is_valid_handle(undef),         0, 'an undefined value is not one');
    is(is_valid_handle(['alice']),     0, 'a reference is not one');
    is(is_valid_handle('alice_1.bob'), 1, 'a plain handle is one');
};

subtest 'the handle helpers reject arguments of the wrong shape' => sub {
    plan tests => 3;

    throws_ok { normalize_handle(['alice']) }
    qr/did\snot\spass\stype\sconstraint/xms, 'a handle is a string';
    throws_ok { normalize_handle_list('alice', {}) }
    qr/did\snot\spass\stype\sconstraint/xms, 'a list holds strings';
    throws_ok { normalize_handle_list(['alice']) }
    qr/did\snot\spass\stype\sconstraint/xms, 'a list is not nested';
};
