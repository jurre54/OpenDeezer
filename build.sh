#!/bin/bash

set -euo pipefail

CERT_PASSWORD="123456"

xtool dev build --scheme OpenDeezer -i
cp xtool/OpenDeezer.ipa OpenDeezer.ipa
rm -f OpenDeezer-signed.ipa
zsign -m cert/cert.mobileprovision -k cert/cert.p12 -p $CERT_PASSWORD -o OpenDeezer-signed.ipa -S OpenDeezer.ipa
rm -f OpenDeezer.ipa

ideviceinstaller install OpenDeezer-signed.ipa
