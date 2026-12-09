package FAIR::Types;

use strict;
use warnings;

use Type::Library -base, -declare => qw(
  ApiKeyList
  CacheData
  CliArguments
  EdgeAttributes
  ExploredSet
  FilePath
  Flag
  Hours
  NodeAttributes
  NodeId
  NodeIdList
  OverlayReport
  PostList
  PostsLimit
  Profile
  SocialGraph
  SocialGraphBundle
  TimestampList
  Username
);

use Type::Utils -all;
use Types::Common::String qw(NonEmptyStr);
use Types::Standard
  qw(Any ArrayRef Bool Dict HashRef InstanceOf Int Num Optional Str Undef
  slurpy);

our $VERSION = '0.2.0';

declare FilePath, as NonEmptyStr;

declare Username, as NonEmptyStr;

declare NodeId, as NonEmptyStr;

declare NodeIdList, as ArrayRef [NodeId];

declare NodeAttributes, as HashRef;

declare EdgeAttributes, as HashRef;

declare ApiKeyList, as ArrayRef [Str];

declare CacheData, as HashRef;

declare ExploredSet, as HashRef;

declare Profile, as HashRef;

declare PostList, as ArrayRef;

declare PostsLimit, as Int;

declare Hours, as Num;

declare Flag, as Bool | InstanceOf ['JSON::PP::Boolean'];

declare TimestampList, as ArrayRef [InstanceOf ['Time::Piece'] | Undef];

declare CliArguments, as ArrayRef [Str];

declare SocialGraph,
  as Dict [
    directed => Flag,
    nodes    => HashRef,
    edges    => HashRef,
    slurpy Any,
  ];

declare SocialGraphBundle,
  as Dict [
    graph      => SocialGraph,
    cache      => Optional [HashRef],
    comparison => Optional [Any],
    slurpy Any,
  ];

declare OverlayReport,
  as Dict [
    seeds            => ArrayRef [Username],
    pairs            => Optional [ArrayRef [HashRef]],
    bridges          => Optional [ArrayRef [HashRef]],
    seed_node_counts => Optional [HashRef],
    slurpy Any,
  ];

__PACKAGE__ -> meta -> make_immutable;

1;
