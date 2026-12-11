# pre-install (create .env manually)
```bash
cp .env.example .env
# edit .env: DB passwords, SECRET_KEY, ALLOWED_HOSTS, SITE_URL
```

# install
```bash
# lan
sudo ./install.sh --nginx lan.conf

# prod
sudo ./install.sh --cert site.domain,www.site.domain --nginx prod.conf
```
