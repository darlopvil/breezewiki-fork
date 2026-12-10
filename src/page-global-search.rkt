#lang racket/base
(require racket/dict
         racket/string
         (prefix-in easy: net/http-easy)
         ; html libs
         html-writing
         ; web server libs
         net/url
         web-server/http
         "application-globals.rkt"
         "data.rkt"
         "fandom-request.rkt"
         "../lib/url-utils.rkt"
         "../lib/xexpr-utils.rkt")

(provide
 page-global-search)

;; The home page form asks for a "wiki name", but what it really needs is the
;; Fandom subdomain (tombraider for tombraider.fandom.com), and people type
;; "Tomb Raider", "Pokémon" or paste a URL. The input is resolved in three steps,
;; keeping requests to Fandom to a minimum:
;;  1. Normalize it locally (no requests): lowercase, strip accents and anything
;;     that can't be part of a subdomain, or take the subdomain (and language) from
;;     a pasted URL.
;;  2. Check that the wiki exists. For English wikis, siteinfo-fetch: the same
;;     request the wiki and search pages make anyway, and it's memoized. For language
;;     wikis, one siteinfo request on that language, cached when it succeeds.
;;  3. Only if it doesn't exist, ask Fandom's community search for similar wikis
;;     and offer them. Results are cached for a day and calls are rate-limited.

(define px-full-wikiname (pregexp (format "^~a$" px-wikiname)))
(define rx-fandom-url
  #px"^(?:https?://)?([a-z0-9-]+)\\.fandom\\.com(?:/([a-z]{2,3}(?:-[a-z]+)?))?(?:/|$)")

(define (strip-diacritics s)
  (regexp-replace* #px"\\p{Mn}" (string-normalize-nfd s) ""))

;; -> (values wikiname-or-#f lang-or-#f)
(define (normalize-wiki-input raw)
  (define s (string-downcase (string-trim raw)))
  (cond
    [(regexp-match rx-fandom-url s)
     => (λ (m) (values (cadr m) (caddr m)))]
    [else
     (define w (regexp-replace* #px"[^a-z0-9-]" (strip-diacritics s) ""))
     (values (and (regexp-match? px-full-wikiname w) w) #f)]))

(define (wiki-exists? wikiname)
  (not (eq? (siteinfo-fetch wikiname) siteinfo-default)))

;; Main page of a language wiki, or #f if that language wiki doesn't exist.
;; siteinfo-fetch is memoized by wikiname only, so language wikis get their own cache.
(define lang-basepage-cache (make-hash))
(define (lang-wiki-basepage wikiname lang)
  (define key (format "~a/~a" wikiname lang))
  (or (hash-ref lang-basepage-cache key #f)
      (let ([base
             (with-handlers ([exn:fail? (λ (e) (eprintf "lang-wiki-basepage ~a: ~a\n" key (exn-message e)) #f)])
               (define res
                 (parameterize ([current-fandom-lang (format "/~a" lang)])
                   (fandom-get-api wikiname '(("action" . "query")
                                              ("meta" . "siteinfo")
                                              ("siprop" . "general")
                                              ("format" . "json")
                                              ("formatversion" . "2")))))
               (and (= (easy:response-status-code res) 200)
                    (let ([m (regexp-match #rx"/wiki/(.*)$" (jp "/query/general/base" (easy:response-json res) ""))])
                      (and m (cadr m)))))])
        (when base
          (when ((hash-count lang-basepage-cache) . >= . 500)
            (hash-clear! lang-basepage-cache))
          (hash-set! lang-basepage-cache key base))
        base)))

;; Fandom community search, cached and rate-limited
(define community-search-url "https://services.fandom.com/unified-search/community-search?")
(define search-timeouts (easy:make-timeout-config #:lease 5 #:connect 5))
(define cache-ttl-ms (* 24 60 60 1000.0))
(define max-cache-entries 500)
(define max-calls-per-minute 20)
(define lock (make-semaphore 1))
(define search-cache (make-hash)) ; query -> (cons expiry results)
(define call-times '())

(define (allow-call!)
  (call-with-semaphore
   lock
   (λ ()
     (define now (current-inexact-milliseconds))
     (set! call-times (filter (λ (t) (t . > . (- now 60000.0))) call-times))
     (cond
       [((length call-times) . < . max-calls-per-minute)
        (set! call-times (cons now call-times))
        #t]
       [else #f]))))

;; -> list of (list sitename subdomain lang-or-#f), or #f if the search isn't available right now
(define (community-search query)
  (define key (string-downcase (string-trim query)))
  (define cached (call-with-semaphore lock (λ () (hash-ref search-cache key #f))))
  (cond
    [(and cached ((car cached) . > . (current-inexact-milliseconds))) (cdr cached)]
    [(not (allow-call!)) #f]
    [else
     (define results
       (with-handlers ([exn:fail? (λ (e) (eprintf "community-search: ~a\n" (exn-message e)) #f)])
         (define res
           (easy:get (string-append community-search-url
                                    (params->query `(("query" . ,key)
                                                     ("lang" . "en")
                                                     ("limit" . "10")
                                                     ("page" . "0"))))
                     #:timeouts search-timeouts))
         (and (= (easy:response-status-code res) 200)
              (for*/list ([r (in-list (hash-ref (easy:response-json res) 'results '()))]
                          [m (in-value (regexp-match #px"^https://([a-z0-9-]+)\\.fandom\\.com/(?:([a-z]{2,3}(?:-[a-z]+)?)/)?$"
                                                     (hash-ref r 'url "")))]
                          #:when m)
                (list (hash-ref r 'name (cadr m)) (cadr m) (caddr m))))))
     (when results
       (call-with-semaphore
        lock
        (λ ()
          (when ((hash-count search-cache) . >= . max-cache-entries)
            (hash-clear! search-cache))
          (hash-set! search-cache key (cons (+ (current-inexact-milliseconds) cache-ttl-ms) results)))))
     results]))

(define (lang-segment lang) (if lang (format "/~a" lang) ""))

;; Where a resolved wiki goes: its search, or its main page when there's no query.
(define (search-dest wikiname lang q)
  (cond
    [(and q (not (equal? q "")))
     (format "/~a~a/search?~a" wikiname (lang-segment lang) (params->query `(("q" . ,q))))]
    ;; a language wiki's main page needs its own siteinfo: let /search resolve it
    [lang (format "/search?~a" (params->query `(("wikiname" . ,(format "~a.fandom.com/~a" wikiname lang))
                                                ("q" . ""))))]
    [else (format "/~a" wikiname)]))

;; reason: 'no-lang, or the result of community-search (list or #f)
(define (wiki-not-found req raw q reason)
  (define content
    `(div (@ (class "bw-404") (style "margin:3rem auto; max-width:680px"))
          (h1 "Wiki no encontrada")
          (p "No hay ninguna wiki de Fandom llamada " (strong ,raw) ". El nombre de la wiki es su "
             "subdominio en Fandom: " (code "tombraider") " para " (code "tombraider.fandom.com") ".")
          ,(cond
             [(eq? reason 'no-lang)
              `(p "Esa wiki no existe en ese idioma. Comprueba la dirección en Fandom.")]
             [(not reason)
              `(p "Las sugerencias de wikis no están disponibles ahora mismo. Vuelve a intentarlo en un minuto.")]
             [(null? reason)
              `(p "No se han encontrado wikis parecidas.")]
             [else
              `(div (p "¿Quizás buscabas alguna de estas?")
                    (ul ,@(for/list ([c (in-list reason)])
                            `(li (a (@ (href ,(search-dest (cadr c) (caddr c) q))) ,(car c))
                                 " " (small ,(format "(~a.fandom.com~a)" (cadr c) (lang-segment (caddr c))))))))])
          (p (a (@ (href "/")) "Volver al inicio"))))
  (response/output
   #:code 404
   #:mime-type #"text/html; charset=utf-8"
   (λ (out)
     (write-html
      (generate-wiki-page
       content
       #:req req
       #:source-url "https://www.fandom.com"
       #:wikiname ""
       #:title "Wiki no encontrada")
      out))))

(define (page-global-search req)
  (define params (url-query (request-uri req)))
  (define raw (dict-ref params 'wikiname #f))
  (define q (let ([q (dict-ref params 'q #f)]) (and q (string-trim q))))
  (response-handler
   (cond
     [(or (not raw) (equal? (string-trim raw) ""))
      (response/output
       #:code 400
       #:mime-type #"text/plain"
       (λ (out)
         (displayln "Requires wikiname and q parameters." out)))]
     [else
      (define-values (wikiname lang) (normalize-wiki-input raw))
      (cond
        [lang
         (define base (lang-wiki-basepage wikiname lang))
         (cond
           [(not base) (wiki-not-found req raw q 'no-lang)]
           [(or (not q) (equal? q "")) (generate-redirect (format "/~a/~a/wiki/~a" wikiname lang base))]
           [else (generate-redirect (search-dest wikiname lang q))])]
        [(and wikiname (wiki-exists? wikiname))
         (if (or (not q) (equal? q ""))
             (generate-redirect
              (format "/~a/wiki/~a" wikiname (or (siteinfo^-basepage (siteinfo-fetch wikiname)) "Main_Page")))
             (generate-redirect (search-dest wikiname #f q)))]
        [else (wiki-not-found req raw q (community-search raw))])])))

(module+ test
  (require rackunit)
  (define (norm s) (call-with-values (λ () (normalize-wiki-input s)) list))
  (check-equal? (norm "Tomb Raider") '("tombraider" #f))
  (check-equal? (norm "  Pokémon ") '("pokemon" #f))
  (check-equal? (norm "Assassin's Creed") '("assassinscreed" #f))
  (check-equal? (norm "https://tombraider.fandom.com/wiki/Scion") '("tombraider" #f))
  (check-equal? (norm "tombraider.fandom.com") '("tombraider" #f))
  (check-equal? (norm "https://pokemon.fandom.com/es/wiki/Pikachu") '("pokemon" "es"))
  (check-equal? (norm "¿?¡!") '(#f #f))
  (check-equal? (search-dest "pokemon" "es" "pikachu") "/pokemon/es/search?q=pikachu")
  (check-equal? (search-dest "tombraider" #f "scion") "/tombraider/search?q=scion")
  (check-equal? (search-dest "tombraider" #f "") "/tombraider"))
