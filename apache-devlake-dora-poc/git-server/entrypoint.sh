#!/bin/sh
set -e
REPO=/srv/git/fake-shop.git
if [ ! -d "$REPO" ]; then
  git init -q --bare -b main "$REPO"
  git -C "$REPO" config daemon.receivepack true
  WORK=$(mktemp -d)
  cp -r /opt/fake-app/. "$WORK"
  git -C "$WORK" init -q -b main
  git -C "$WORK" add .
  git -C "$WORK" -c user.name=fake-dev -c user.email=dev@fake-shop.local commit -q -m "Initial commit of fake-shop"
  git -C "$WORK" push -q "$REPO" main
  rm -rf "$WORK"
fi
exec git daemon --reuseaddr --export-all --enable=receive-pack --base-path=/srv/git /srv/git
