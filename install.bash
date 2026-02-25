#!/bin/bash

export DEBIAN_FRONTEND=noninteractive

printf "Enter ORIGIN domain (e.g., origin.com): "
read -r ORIGIN_DOMAIN
printf "Enter PROXY domain (e.g., proxy.com): "
read -r PROXY_DOMAIN
printf "Enter ADMIN email: "
read -r ADMIN_EMAIL

apt update
apt install -y nginx psmisc certbot python3-certbot-nginx

systemctl stop nginx
fuser -k 80/tcp 2>/dev/null
fuser -k 443/tcp 2>/dev/null

rm -rf /etc/letsencrypt/live/$PROXY_DOMAIN
rm -rf /etc/letsencrypt/archive/$PROXY_DOMAIN
rm -rf /etc/letsencrypt/renewal/$PROXY_DOMAIN.conf
rm -f /etc/nginx/sites-enabled/default

cat <<EOF > /etc/nginx/nginx.conf
user www-data;
worker_processes auto;
worker_rlimit_nofile 65535;
pid /run/nginx.pid;

events {
    worker_connections 20480;
    multi_accept on;
    use epoll;
}

http {
    charset utf-8;
    sendfile on;
    tcp_nopush on;
    tcp_nodelay on;
    server_tokens off;
    log_not_found off;
    keepalive_timeout 65;
    types_hash_max_size 2048;
    client_max_body_size 64M;

    include /etc/nginx/mime.types;
    default_type application/octet-stream;

    access_log off;
    error_log /var/log/nginx/error.log crit;

    resolver 1.1.1.1 1.0.0.1 8.8.8.8 8.8.4.4 valid=300s;
    resolver_timeout 5s;

    server {
        listen 80;
        server_name $PROXY_DOMAIN;
        location /.well-known/acme-challenge/ {
            root /var/www/html;
        }
        location / {
            return 301 https://\$host\$request_uri;
        }
    }
}
EOF

nginx -t && systemctl start nginx

certbot certonly --nginx -d $PROXY_DOMAIN --non-interactive --agree-tos --email $ADMIN_EMAIL --force-renewal

if [ $? -eq 0 ]; then
    cat <<EOF > /etc/nginx/nginx.conf
user www-data;
worker_processes auto;
worker_rlimit_nofile 65535;
pid /run/nginx.pid;

events {
    worker_connections 20480;
    multi_accept on;
    use epoll;
}

http {
    charset utf-8;
    sendfile on;
    tcp_nopush on;
    tcp_nodelay on;
    server_tokens off;
    log_not_found off;
    keepalive_timeout 75;
    types_hash_max_size 2048;
    client_max_body_size 64M;

    include /etc/nginx/mime.types;
    default_type application/octet-stream;

    access_log off;
    error_log /var/log/nginx/error.log crit;

    resolver 1.1.1.1 1.0.0.1 8.8.8.8 8.8.4.4 valid=300s;
    resolver_timeout 5s;

    ssl_session_timeout 1d;
    ssl_session_cache shared:SSL:10m;
    ssl_session_tickets off;

    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305:DHE-RSA-AES128-GCM-SHA256:DHE-RSA-AES256-GCM-SHA384;
    ssl_prefer_server_ciphers on;

    proxy_buffer_size 128k;
    proxy_buffers 4 256k;
    proxy_busy_buffers_size 256k;

    map \$http_upgrade \$connection_upgrade {
        default upgrade;
        ''      close;
    }

    server {
        listen 80;
        server_name _;
        location /.well-known/acme-challenge/ {
            root /var/www/html;
        }
        location / {
            return 301 https://\$host\$request_uri;
        }
    }

    server {
        listen 443 ssl http2;
        server_name $PROXY_DOMAIN;

        ssl_certificate /etc/letsencrypt/live/$PROXY_DOMAIN/fullchain.pem;
        ssl_certificate_key /etc/letsencrypt/live/$PROXY_DOMAIN/privkey.pem;

        location / {
            set \$backend "$ORIGIN_DOMAIN";
            proxy_pass http://\$backend;
            
            proxy_http_version 1.1;
            proxy_set_header Upgrade \$http_upgrade;
            proxy_set_header Connection \$connection_upgrade;
            
            proxy_set_header Host \$host;
            proxy_set_header X-Real-IP \$remote_addr;
            proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto \$scheme;

            proxy_connect_timeout 15s;
            proxy_send_timeout 900s;
            proxy_read_timeout 900s;
            
            proxy_next_upstream error timeout http_502 http_504;
        }
    }
}
EOF
    systemctl enable certbot.timer
    systemctl start certbot.timer
    nginx -t && systemctl reload nginx
    echo "Setup finished successfully."
else
    echo "Certbot failed. Check your DNS and domain."
    exit 1
fi
