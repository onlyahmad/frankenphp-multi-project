
FROM dunglas/frankenphp:php8.2.35

ENV SERVER_NAME=":80"

WORKDIR /app

# Validate PHP version
RUN php -r 'if (PHP_VERSION_ID < 80235) { \
    fwrite(STDERR, "PHP 8.2.35+ required; found " . PHP_VERSION . PHP_EOL); \
    exit(1); \
}'

# Runtime dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
    libjpeg62-turbo \
    libpng16-16t64 \
    libwebp7 \
    libicu76 \
    libzip5 \
    zlib1g \
    libonig5 \
    imagemagick \
    curl \
    default-mysql-client \
    zip \
    unzip \
    && rm -rf /var/lib/apt/lists/*

# Build dependencies and PHP extensions
RUN apt-get update && apt-get install -y --no-install-recommends \
    $PHPIZE_DEPS \
    libicu-dev \
    libzip-dev \
    zlib1g-dev \
    libjpeg62-turbo-dev \
    libpng-dev \
    libwebp-dev \
    libonig-dev \
    libmagickwand-dev \
    && docker-php-ext-configure gd \
        --with-jpeg \
        --with-webp \
    && pecl install xdebug \
    && pecl install imagick \
    && docker-php-ext-install -j"$(nproc)" \
        pdo \
        pdo_mysql \
        zip \
        intl \
        gd \
    && docker-php-ext-enable \
        xdebug \
        imagick \
    && apt-get purge -y --auto-remove \
        $PHPIZE_DEPS \
        libicu-dev \
        libzip-dev \
        zlib1g-dev \
        libjpeg62-turbo-dev \
        libpng-dev \
        libwebp-dev \
        libonig-dev \
        libmagickwand-dev \
    && rm -rf /var/lib/apt/lists/* /tmp/*

# Xdebug configuration
COPY ./xdebug.ini /usr/local/etc/php/conf.d/xdebug.ini

# Install Composer
RUN curl -fsSL https://getcomposer.org/installer -o /tmp/composer-setup.php \
    && php /tmp/composer-setup.php \
        --install-dir=/usr/bin \
        --filename=composer \
    && rm -f /tmp/composer-setup.php

EXPOSE 80

