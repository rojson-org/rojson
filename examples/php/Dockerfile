FROM composer:2 AS dependencies
WORKDIR /app
COPY composer.json ./
RUN composer install --no-dev --optimize-autoloader

FROM rojson/php:8.4-apache
RUN mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"
COPY apache.conf /etc/apache2/sites-available/000-default.conf
RUN echo "Listen 8000" > /etc/apache2/ports.conf
WORKDIR /var/www
COPY --from=dependencies /app/vendor vendor
COPY client.php ./
COPY public html
USER www-data
EXPOSE 8000
