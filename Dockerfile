ARG RUBY_VERSION=3.3.14
ARG NODE_MAJOR=22
FROM node:${NODE_MAJOR}-bookworm-slim AS node
FROM ruby:${RUBY_VERSION}-slim-bookworm

# The official Node 22 image ships npm and Yarn Classic for the yarn.lock workspaces.
COPY --from=node /usr/local/ /usr/local/
COPY --from=node /opt/ /opt/
COPY .docker-files/deps.sh /docker-files/deps.sh
RUN sh /docker-files/deps.sh

ENV LANG=C.UTF-8 BUNDLE_JOBS=4 BUNDLE_RETRY=3
WORKDIR /tmp
COPY Gemfile Gemfile.lock ./
RUN gem install --no-document bundler -v "$(awk '/^BUNDLED WITH/{getline; print $1}' Gemfile.lock)" \
    && bundle install \
    && rm -f Gemfile Gemfile.lock

RUN adduser --disabled-password --gecos "" docker \
    && mkdir -p /usr/src/app && chown docker:docker /usr/src/app

# Ensure setuid and setgid permissions are removed
RUN find / -perm /6000 -type f -exec chmod a-s {} \; || true

USER docker
WORKDIR /usr/src/app
COPY --chown=docker:docker . .

ARG APP_ENV=production
# Rails and URLcrypt each decode one hex layer. Keep the build-only value
# printable after both steps so it can be stored in the process environment.
RUN CYPRESS_INSTALL_BINARY=0 yarn install --frozen-lockfile --non-interactive \
    && NODE_OPTIONS="--max-old-space-size=2048" \
       SKIP_YARN_INSTALL=1 \
       RAILS_ENV=${APP_ENV} \
       AWS_ACCESS_KEY_ID=aa00000 \
       AWS_SECRET_ACCESS_KEY=aa0000 \
       AWS_S3_BUCKET=test \
       AWS_S3_REGION=us-east-1 \
       SECRET_KEY_BASE="$(ruby -rsecurerandom -e 'print SecureRandom.hex(32).unpack1("H*").unpack1("H*")')" \
       bundle exec rails assets:precompile \
    && rm -rf node_modules tmp/cache \
    && yarn cache clean
