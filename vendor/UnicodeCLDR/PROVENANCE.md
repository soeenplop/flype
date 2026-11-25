# Unicode CLDR emoji annotations provenance

Upstream: https://github.com/unicode-org/cldr, tag `release-48`, files `common/annotations/<language>.xml` and
`common/annotationsDerived/<language>.xml` for de, en, fr, it, es and nl.

SHA-256:

```
12eb92612539223d4dcfaec3c45437a31a82022b1c59160873fa4d4439dd7d07  annotations/de.xml
8511aadd046fdba2f0ffe590266ced8bbf48175ad139b2675d85d7141057b235  annotations/en.xml
fe8384e9cd2ee0998eb00ddf5549272eb5b56739e539ef33fedcd727fce5026a  annotations/es.xml
d832108eabaad757700107dab95b3d9b0a198e46c34db3f255f80fe399cfbe94  annotations/fr.xml
7963c1a757bef01f28aa2b9140111246f0eb8e31adc6aa1bfe224d5566a0a297  annotations/it.xml
b8bbd9ae8a642a100cd368a71535b23588beb91a342786a3cf00aaea8cd16f02  annotations/nl.xml
c7511229fdfa1471cecba195ff4a094d70507a320e5364e0edc8ca5c72eeae09  annotationsDerived/de.xml
d76bd041c8c9e7b00b716aff8b7d9dbf509877010e191d5efd068be2553e066e  annotationsDerived/en.xml
ea9b3abc0a2c73a815faec1034764b6a503d14638ad4fb9556d8a7341838672c  annotationsDerived/es.xml
f76bab496c0e1a9ae8fc309a6a01a313089ec167289db59c308a33cfd225f78b  annotationsDerived/fr.xml
c42aa1e1965312251821dd3ae83097f631788982effae147954fc0754e687ed1  annotationsDerived/it.xml
8f9254de9a8ffdf9a977d626893053e35d21ea099a6acabc38423d10ba8bd02f  annotationsDerived/nl.xml
```

The files are unchanged. `scripts/generate_emoji.py` reads the names and keywords and writes
`ios/Keyboard/EmojiSearch+Data.swift`, which the keyboard's emoji search uses. Run the script again after replacing
the files with a newer release.

## License

Unicode License v3, in `LICENSE.txt` (from the release's `LICENSE`). It allows use, copying and distribution, provided
the copyright and permission notice stays with the data.
