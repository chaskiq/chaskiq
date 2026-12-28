#!/bin/sh
set -eu

apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -yq --no-install-recommends \
  build-essential ca-certificates curl git imagemagick less \
  libpq-dev libyaml-dev postgresql-client zlib1g-dev
rm -rf /var/lib/apt/lists/*
