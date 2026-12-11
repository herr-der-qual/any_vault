# pre-install
```bash
# edit .env: DB passwords, SECRET_KEY, ALLOWED_HOSTS, SITE_URL
cp .env.example .env
```

# install
```bash
# lan
sudo ./install.sh --nginx lan.conf

# prod
sudo ./install.sh --cert site.domain,www.site.domain --nginx prod.conf
```
