# Sourced by build.sh and harness.sh. Provides sign_app <bundle>.
# Uses SIGN_IDENTITY when set, otherwise a local self-signed certificate kept in its own keychain.

signing_dir="$work/signing"
signing_keychain="$signing_dir/trio.keychain-db"

create_local_identity() {
    mkdir -p "$signing_dir"
    chmod 700 "$signing_dir"
    local scratch password
    scratch=$(mktemp -d)
    password=$(/usr/bin/openssl rand -hex 24)
    cat > "$scratch/cert.cnf" <<'CNF'
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=Trio Local Signing
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
    (umask 077
        /usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes -config "$scratch/cert.cnf" -keyout "$scratch/key.pem" -out "$scratch/cert.pem" 2>/dev/null
        /usr/bin/openssl pkcs12 -export -inkey "$scratch/key.pem" -in "$scratch/cert.pem" -out "$scratch/id.p12" -passout "pass:$password"
        print -r -- "$password" > "$signing_dir/password"
        /usr/bin/openssl x509 -in "$scratch/cert.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d : > "$signing_dir/identity")
    security create-keychain -p "$password" "$signing_keychain"
    security unlock-keychain -p "$password" "$signing_keychain"
    security import "$scratch/id.p12" -k "$signing_keychain" -P "$password" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$signing_keychain" >/dev/null 2>&1
    rm -r "$scratch"
}

sign_app() {
    if [[ -n "${SIGN_IDENTITY:-}" ]]; then
        local -a timestamp=()
        [[ $SIGN_IDENTITY == "Developer ID"* ]] && timestamp=(--timestamp)
        codesign --force --options runtime $timestamp --sign "$SIGN_IDENTITY" "$1"
        return
    fi
    [[ -f "$signing_dir/identity" ]] || create_local_identity
    local -a previous
    previous=("${(@f)$(security list-keychains -d user | sed 's/^ *"//; s/"$//')}")
    security unlock-keychain -p "$(<"$signing_dir/password")" "$signing_keychain"
    {
        security list-keychains -d user -s "${previous[@]}" "$signing_keychain"
        codesign --force --options runtime --sign "$(<"$signing_dir/identity")" "$1"
    } always {
        security list-keychains -d user -s "${previous[@]}"
    }
}
