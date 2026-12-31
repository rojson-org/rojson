FROM ruby:4.1 AS dependencies
WORKDIR /app
COPY Gemfile ./
RUN bundle install

FROM ruby:4.1-slim
WORKDIR /app
COPY --from=dependencies /usr/local/bundle /usr/local/bundle
COPY . .
COPY --from=dependencies /app/Gemfile.lock ./
USER nobody
EXPOSE 8000
CMD ["bundle", "exec", "puma", "-C", "puma.rb"]
