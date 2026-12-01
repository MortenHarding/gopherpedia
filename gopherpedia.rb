#!/usr/bin/env ruby
# -*- coding: utf-8 -*-

$: << File.dirname(__FILE__) unless $:.include? File.dirname(__FILE__)

require "rubygems"
require "bundler/setup"
require "trilogy"
require "sequel"
require "i18n"

require 'parser'
require 'fetcher'
require 'daily'
require 'uri'

USE_DB = ENV['GOPHERPEDIA_DB_URI'] != nil

I18n.load_path = Dir[File.join(__dir__, "config/locales", "*.yml")]

I18n.default_locale = :en
I18n.backend.load_translations

puts "Locale files: #{I18n.load_path.inspect}"
puts "Available locales: #{I18n.available_locales.inspect}"
puts "Danish translation: #{I18n.t('index.welcome', locale: :da)}"

port = ENV.fetch('GOPHER_PORT', 70).to_i
host = ENV.fetch('GOPHER_HOST', '0.0.0.0')

public_host = ENV.fetch(
  'GOPHER_PUBLIC_HOST',
  'localhost'
  #'gopherpedia.gopherspace.dk'
)

puts "HOST #{host} PORT #{port}"
puts "Locales: #{I18n.load_path.inspect}"

#
# This is a fairly simple wrapper around a DB constant that will check
# the connection status before returning the db handle. Sequel seems
# to like having a constant variable for the connection, and the
# alternative of reconnecting for each request seems ridiculous, so
# this basically fakes being a constant.
#
class DbWrapper
  MY_DB = nil
  class << self
    def connect_to_db
      self.const_set(:MY_DB, Sequel.connect(ENV['GOPHERPEDIA_DB_URI'].gsub(/^mysql2/, 'trilogy')))
    end

    def DB
      if !self.const_get(:MY_DB)&.test_connection
        self.connect_to_db
      else
        self.const_get(:MY_DB)
      end
    end
  end
end


require 'gopher2000'

set :non_blocking, false
set :host, host
set :port, port


LOCALE_MATCH = %r{\A/lang=(\w+)}

before_action do |selector, params|
  selector = URI::DEFAULT_PARSER.unescape(selector)

  puts "REQUEST: #{selector}"

  if re = LOCALE_MATCH.match(selector)
    requested_locale = re[1].to_sym

    if I18n.available_locales.include?(requested_locale)
      params['lang'] = requested_locale.to_s
      selector = selector.sub(LOCALE_MATCH, '')
      selector = '/' if selector.empty?

      I18n.locale = requested_locale

      puts "Setting locale to #{I18n.locale}: #{selector}"
    else
      I18n.locale = I18n.default_locale
      params['lang'] = I18n.default_locale.to_s
    end
  else
    params['lang'] = I18n.default_locale.to_s
    I18n.locale = I18n.default_locale
  end

  return selector, params
end


#
# main index for the server
#
menu :index do |pagelist, featured, locale|
  locale ||= I18n.default_locale
  prefix = (locale == I18n.default_locale) ? "" : "lang=#{locale}"
  figlet "Gopherpedia","straight"
  br
  block I18n.t('index.welcome')

  # use br(x) to add x space between lines
  br

  # ask for some input
  #text I18n.t('index.search_header')
  input I18n.t('index.search_input'), "#{prefix}/lookup", public_host
  br

  width(32)
  header(I18n.t('index.featured_content'),style='_')
  br
  width(67)
  featured.reverse.each do |f|
    text_link "#{f[:date].strftime(I18n.t('.date'))}: #{f[:title]}", "#{prefix}/#{f[:title]}", public_host
  end
  br

  width(32)
  header(I18n.t('index.recent_pages'),style='_')
  br
  width(67)
  pagelist.each do |p|
    text_link p, "/#{prefix}/#{p}", public_host
  end
  br

  width(32)
  header(I18n.t('index.options'),style='_')
  br
  width(67)
    if I18n.available_locales.count > 1
    block I18n.t('index.pick_a_language')
    I18n.available_locales.each do |locale|
      menu I18n.t(:name, locale:), "/lang=#{locale}", public_host
    end
  end

  br
  menu I18n.t('index.more_about'), "/about", public_host

end

route '/about' do
  render :about
end

menu :about do
  figlet "Gopher","straight"
  br

  block "In 1991, the Gopher protocol was born -- a method of searching for and distributing information on the Internet. Gopher was intended to be easy to implement and use, and for a little while, it was very popular."
  br

  block "Of course, HTTP and the World Wide Web launched right around that time, and it wasn't long before the Web was proven to be a better platform. Gopher has survived to this day, but the WWW reigns supreme."
  br

  block "So, I built Gopherpedia. It runs on Gopher2000 (https://github.com/muffinista/gopher2000), a Ruby library I wrote for developing Gopher services. The web proxy to Gopherpedia is GoPHPer (https://github.com/muffinista/gophper-proxy), which I also wrote."
  br

  text_link "more about the Gopher protocol", "Gopher (protocol)", public_host

  http "gopher2000 - a ruby gopher server", "http://github.com/muffinista/gopher2000", public_host
  http "gophper-proxy - a modern PHP gopher proxy", "http://github.com/muffinista/gophper-proxy", public_host

  br
  menu "back to gopherpedia", "/", public_host
end


#
# actions have access to the request object, and can grab the following data:
#
# input: The input string, if provided (for searches, etc)
# selector: The path of the request being made
# ip_address: The remote IP address
#
route '/lookup' do
  key = request.input.strip
  f = Fetcher.new(I18n.locale)
  total, results = f.search(key)

  render :search, key, total, results, I18n.locale
end

#
# main route
#
route '/*' do
  title = params[:splat].strip
  
  if title && title != '/' && title.length > 0
    begin
      f = Fetcher.new(I18n.locale)
      data = f.get(title)
      if redirect = data.match(/^#REDIRECT ?\[\[([^\]]+)\]\]/)
        data = f.get(redirect[1])
      end
      
      p = Parser.new
      a = p.parse(data)
    
      if USE_DB && !data.nil? && data != ""
        DbWrapper.DB[:pages].insert(title:, locale: I18n.locale.to_s)
      end
    
      render :article, title, a
    rescue StandardError => ex
      render :error, ex.message
    end

  else
    # generate a list of recent page requests
    pagelist = if USE_DB
                 DbWrapper.DB[:pages]
                   .select(:title,
                           Sequel.function(:max, :viewed_at).as(:viewed_at))
                   .where(locale: I18n.locale.to_s)
                   .group_by(:title)
                   .order(Sequel.desc(:viewed_at))
                   .limit(20)
                   .collect { |p| p[:title] }
               else
                 []
               end

    # pull featured content
    f = FeaturedContent.new(I18n.locale)
    featured = f.fetch
    
    render :index, pagelist, featured, I18n.locale
  end
end

#
# output the results of a search request
#
menu :search do |key, total, results, locale|
  prefix = (locale == I18n.default_locale) ? "" : "lang=#{locale}"
  
  br
  text "RESULTS FOR #{key}"
  br
  results.each do |x|
    text_link x, "#{prefix}/#{x}", public_host
  end
  br
  text "Powered by Gopher 2000"
end


menu :error do |code|
  figlet "Ooops","straight"
  br

  text I18n.t('error.heading')
  br
  br
  error "Error #{code.to_s}"
  br
  br
  menu I18n.t('.back_to'), "/", public_host
end

text :article do |title, article|
  br

  width(30)
  big_header(title,style='_')
  width(67)
  article.sections.reject { |k, v|
    v.output.length == 0 || v.output.gsub("*", "").strip.length == 0
  }.each do |k, section|
    if section.level < 2
      width(30)
      header(section.title,style='_')
      br
      width(67)
    else
      width(30)
      small_header(section.title,style='_')
      br
      width(67)
    end
    block section.output
    br(2)
  end

  width(30)
  small_header("License",style='_')
  text "All content on Gopherpedia comes from Wikipedia, and is licensed under CC-BY-SA"
  text "License URL: http://creativecommons.org/licenses/by-sa/3.0/"
  text "Original Article: http://en.wikipedia.org/wiki/#{title.gsub(/ /, '_')}"

end
