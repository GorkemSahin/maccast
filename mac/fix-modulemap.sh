# Some Command Line Tools installs have two files defining SwiftBridging, which breaks every Swift build.
# This hides the older one from the compiler for this build only. Prints extra swiftc flags.
D=/Library/Developer/CommandLineTools/usr/include/swift
if [ -f $D/module.modulemap ] && [ -f $D/bridging.modulemap ]; then
  T=$(mktemp -d); : > "$T/empty"
  printf '{"version":0,"case-sensitive":"false","roots":[{"name":"%s","type":"directory","contents":[{"name":"module.modulemap","type":"file","external-contents":"%s"}]}]}' "$D" "$T/empty" > "$T/v.yaml"
  echo "-vfsoverlay $T/v.yaml -Xcc -ivfsoverlay -Xcc $T/v.yaml"
fi
