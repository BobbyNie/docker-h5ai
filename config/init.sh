#!/usr/bin/env bash
set -euo pipefail

msg() {
    printf '%s\n' "$1"
}

contains_auth_config() {
    grep -q '^[[:space:]]*auth_basic_user_file[[:space:]]*/config/nginx/\.htpasswd;' "$conf_nginx"
}

h5ai_version() {
    local options_path="$1"

    if [ ! -f "$options_path" ]; then
        printf '0\n'
        return
    fi

    head -n 1 "$options_path" | awk '{print $3}' | sed 's/[^0-9]//g'
}

# Display environment variables
printf 'Variables:\n\t- PUID=%s\n\t- PGID=%s\n\t- TZ=%s\n\t- HTPASSWD=%s\n\t- HTPASSWD_USER=%s\n\t- HTPASSWD_PW=%s\n' \
    "$PUID" \
    "$PGID" \
    "$TZ" \
    "$HTPASSWD" \
    "$HTPASSWD_USER" \
    "$([ -n "$HTPASSWD_PW" ] && printf '<set>' || printf '<empty>')"

if ! grep -qF "date.timezone=\"$TZ\"" /etc/php81/conf.d/00_timezone.ini; then
    msg "Configure timezone for PHP..."
    printf '[Date]\ndate.timezone="%s"\n' "$TZ" > /etc/php81/conf.d/00_timezone.ini
fi

msg "Make config directories..."
mkdir -p /config/{nginx,h5ai}

msg "Add dummy user for better handle permission..."
useradd -u 911 -U -d /config -s /bin/false abc && usermod -G users abc
groupmod -o -g "$PGID" abc
usermod -o -u "$PUID" abc

# Locations of configuration files
orig_nginx="/etc/nginx/conf.d/h5ai.conf"
orig_h5ai="/usr/share/h5ai/_h5ai"
conf_nginx="/config/nginx/h5ai.conf"
conf_h5ai="/config/h5ai/_h5ai"
conf_htpwd="/config/nginx/.htpasswd"
options_file="/private/conf/options.json"

msg "Check configuration files for Nginx..."
if [ ! -f "$conf_nginx" ]; then
    msg "Copy original setup files to /config folder..."
    cp -arf "$orig_nginx" "$conf_nginx"
else
    msg "User setup files found: $conf_nginx"
    msg "Remove image's default setup files and copy the previous version..."
fi
rm -f "$orig_nginx"
ln -s "$conf_nginx" "$orig_nginx"

msg "Check configuration files for h5ai..."
if [ ! -d "$conf_h5ai" ]; then
    msg "Copy original setup files to /config folder..."
    cp -arf "$orig_h5ai" "$conf_h5ai"
else
    msg "User setup files found: $conf_h5ai"

    msg "Check if h5ai version updated..."
    new_ver=$(h5ai_version "$orig_h5ai$options_file")
    pre_ver=$(h5ai_version "$conf_h5ai$options_file")
    if [ "${new_ver:-0}" -gt "${pre_ver:-0}" ]; then
        msg "New version detected. Make existing options.json backup file..."
        cp "$conf_h5ai$options_file" "/config/$(date '+%Y%m%d_%H%M%S')_options.json.bak"

        msg "Remove existing h5ai files..."
        rm -rf "$conf_h5ai"

        msg "Copy the new version..."
        cp -arf "$orig_h5ai" "$conf_h5ai"
    fi

    msg "Remove image's default setup files and copy the existing version..."
fi
rm -rf "$orig_h5ai"
ln -s "$conf_h5ai" "$orig_h5ai"

msg "Set permission for caching..."
chmod -R u+rwX,go-rwx "$conf_h5ai/public/cache"
chmod -R u+rwX,go-rwx "$conf_h5ai/private/cache"

# If a user wants to set htpasswd
if [ "$HTPASSWD" = "true" ]; then
    if [ ! -f "$conf_htpwd" ]; then
        msg "Create an authenticate account for h5ai website..."

        if [ -z "$HTPASSWD_PW" ]; then
            msg "Please enter a password for user $HTPASSWD_USER"

            # Create a new htpasswd file with user's entered password
            htpasswd -c "$conf_htpwd" "$HTPASSWD_USER"
        else
            # Create a new htpasswd file with environment variables
            htpasswd -b -c "$conf_htpwd" "$HTPASSWD_USER" "$HTPASSWD_PW"
        fi
    else
        msg "User setup files found: $conf_htpwd"
    fi

    # Patch Nginx server instance
    if ! contains_auth_config; then
        patch -p1 "$conf_nginx" -i /h5ai.conf.htpasswd.patch
    fi
else
    if contains_auth_config; then
        msg "HTPASSWD not configured but Nginx server sets. Reverse the patch..."
        patch -R -p1 "$conf_nginx" -i /h5ai.conf.htpasswd.patch
    fi
fi

msg "Fix ownership for Nginx and php-fpm..."
sed -i "s#user  nginx;.*#user  abc;#g" /etc/nginx/nginx.conf
sed -i "s#user = nobody.*#user = abc#g" /etc/php81/php-fpm.d/www.conf
sed -i "s#group = nobody.*#group = abc#g" /etc/php81/php-fpm.d/www.conf

msg "Set ownership to the configuration files..."
chown -R abc:abc /config

msg "Start supervisord..."
supervisord -c /etc/supervisor/conf.d/supervisord.conf
