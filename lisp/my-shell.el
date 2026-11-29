;;; my-shell.el --- TRAMP 與 Ghostel 終端機 -*- lexical-binding: t -*-

;;; Code:

(require 'subr-x)

;; --- TRAMP

(require 'tramp)
;; 讓 TRAMP 讀取遠端使用者登入 shell 的 PATH (~/.profile, ~/.bashrc 等)
(add-to-list 'tramp-remote-path 'tramp-own-remote-path t)
;; 使用 ~ 動態指向當前遠端使用者的家目錄，並排在最前面優先於 /usr/bin
(add-to-list 'tramp-remote-path "~/.local/node/bin")
(add-to-list 'tramp-remote-path "~/.local/bin")
;; 遠端用預設位置 clone lyanemacs 並跑過 `scripts/setup.sh lsp' 時的 LSP
(dolist (dir '("vendor/bin" "node_modules/.bin" ".venv/bin"))
  (add-to-list 'tramp-remote-path (concat "~/repos/lyanemacs/" dir) t))

;; --- Ghostel

;; ghostel 的 :config 會加到 project-switch-commands
(require 'project)

(defun my-new-ghostel ()
  "Create a new Ghostel terminal.

Local:
  *ghostel*
  *ghostel*<1>
  *ghostel*<2>

TRAMP:
  *tghostel:HOST*
  *tghostel:HOST*<1>
  *tghostel:HOST*<2>

HOST may be a hostname or IP address."
  (interactive)
  (let ((ghostel-buffer-name
         (let ((remote-host (file-remote-p default-directory 'host)))
           (if remote-host
               (format "*tghostel:%s*" remote-host)
             "*ghostel*"))))
    ;; Non-numeric prefix arg = always create a new terminal
    (ghostel '(4))))

(defun my-ghostel-ssh-hosts (file include-directory &optional parents)
  "Return literal SSH Host aliases in FILE and its Include files.
Resolve relative includes against INCLUDE-DIRECTORY.  PARENTS tracks
the files already being read to avoid recursive includes."
  (when (and (file-regular-p file) (file-readable-p file))
    (let ((true-name (file-truename file)))
      (unless (member true-name parents)
        (with-temp-buffer
          (insert-file-contents file)
          (let ((case-fold-search t)
                (parents (cons true-name parents))
                hosts)
            (while (re-search-forward
                    (rx bol (* blank) (group (or "host" "include"))
                        (+ (any " \t="))
                        (group (* (or (not (any "#\"\n"))
                                      (seq "\"" (* (not (any "\"\n"))) "\"")))))
                    nil t)
              (let ((directive (downcase (match-string 1)))
                    (values (split-string-and-unquote (match-string 2))))
                (dolist (value values)
                  (if (equal directive "include")
                      (dolist (included
                               (file-expand-wildcards
                                (expand-file-name value include-directory) t))
                        (setq hosts
                              (nconc (my-ghostel-ssh-hosts
                                      included include-directory parents)
                                     hosts)))
                    (when (string-match-p "\\`[%._[:alnum:]-]+\\'" value)
                      (push value hosts))))))
            hosts))))))

(defun my-new-remote-ghostel ()
  "Read SSH connection details and open a new remote Ghostel terminal."
  (interactive)
  (let* ((default-directory (expand-file-name "~/"))
         (aliases (delete-dups
                   (append (my-ghostel-ssh-hosts "~/.ssh/config" "~/.ssh/")
                           (my-ghostel-ssh-hosts "/etc/ssh/ssh_config" "/etc/ssh/"))))
         (user-or-alias
          (string-trim (completing-read "SSH user or Host alias: " aliases)))
         (alias (assoc-string user-or-alias aliases t))
         (host (string-trim
                (read-string (if alias
                                 "SSH host or IP (empty for alias): "
                               "SSH host or IP: "))))
         (user user-or-alias))
    (when (string-empty-p host)
      (unless alias
        (user-error "Enter a host or IP, or choose an SSH Host alias"))
      (setq host alias
            user nil))
    (when (and (string-prefix-p "[" host) (string-suffix-p "]" host))
      (setq host (substring host 1 -1)))
    (unless (string-match-p
             (concat "\\`\\(?:" tramp-host-regexp "\\|" tramp-ipv6-regexp "\\)\\'")
             host)
      (user-error "Invalid SSH host or IP"))
    (when (and user
               (not (string-match-p
                     (concat "\\`\\(?:" tramp-user-regexp "\\)\\'") user)))
      (user-error "Invalid SSH user"))
    (let ((port (string-trim (read-string "SSH port (optional): "))))
      (unless (or (string-empty-p port)
                  (and (string-match-p "\\`[0-9]+\\'" port)
                       (<= 1 (string-to-number port) 65535)))
        (user-error "SSH port must be between 1 and 65535"))
      (let* ((path (read-string "Remote path (default ~): " nil nil "~"))
             (directory (cond
                         ((or (string-prefix-p "/" path)
                              (string-prefix-p "~" path))
                          path)
                         (t (concat "~/" path))))
             (default-directory
              (tramp-make-tramp-file-name
               (make-tramp-file-name
                :method "ssh" :user user :host host :port port
                :localname (file-name-as-directory directory)))))
        (my-new-ghostel)))))

(defun my-new-local-ghostel ()
  "Read a local directory and open a new Ghostel terminal there."
  (interactive)
  (let* ((default-directory (if (file-remote-p default-directory)
                                (expand-file-name "~/")
                              default-directory))
         (directory (read-directory-name "Local path: " nil default-directory t)))
    (when (file-remote-p directory)
      (user-error "Choose a local directory"))
    (let ((default-directory (file-name-as-directory (expand-file-name directory))))
      (my-new-ghostel))))

(defun my-ghostel-sync-remote-directory ()
  "Set this remote Ghostel buffer's directory from its shell's PWD.
Run at an empty shell prompt.  Ghostel applies the OSC 7 reply using
the buffer's existing TRAMP connection."
  (interactive)
  (unless (and (derived-mode-p 'ghostel-mode)
               (file-remote-p default-directory)
               (process-live-p ghostel--process))
    (user-error "Open a live TRAMP Ghostel buffer first"))
  (unless (and (not (ghostel-command-running-p))
               (if (eq ghostel--input-mode 'line)
                   (string-empty-p (ghostel--line-mode-input-text))
                 (when-let* ((start (ghostel--cursor-row-input-start)))
                   (and (= start ghostel--cursor-char-pos)
                        (save-excursion
                          (goto-char start)
                          (looking-at-p "[ \t]*$"))))))
    (user-error "Sync from an empty shell prompt"))
  ;; A fresh authority prevents an identical OSC 7 report from being
  ;; deduplicated.  Ghostel uses the existing TRAMP prefix for foreign hosts.
  (let ((command (concat "printf '\\033]7;kitty-shell-cwd://ghostel-"
                         (format-time-string "%s%N")
                         ".invalid%s\\007' \"$PWD\"")))
    (if (eq ghostel--input-mode 'line)
        (ghostel-line-mode-send-input command)
      (ghostel-send-string command)
      (ghostel-send-key "return"))))

(defun my-switch-ghostel-buffer ()
  "Select an existing Ghostel buffer by number, showing its directory.
Include local *ghostel* buffers and remote *tghostel:HOST* buffers,
including numbered suffixes.  Show remote hosts and suffixes in
the completion list, and accept the number alone to switch."
  (interactive)
  (let ((name-regexp
         "\\`\\*\\(?:ghostel\\|tghostel:\\([^*]+\\)\\)\\*\\(<[0-9]+>\\)?\\'")
        buffers entries
        (index 0))
    (dolist (buffer (buffer-list))
      (with-current-buffer buffer
        (when (and (derived-mode-p 'ghostel-mode)
                   (string-match-p name-regexp (buffer-name)))
          (push buffer buffers))))
    (unless buffers
      (user-error "No Ghostel buffers"))
    (setq buffers
          (sort buffers
                (lambda (left right)
                  (string-version-lessp (buffer-name left)
                                        (buffer-name right)))))
    (dolist (buffer buffers)
      (with-current-buffer buffer
        (let* ((name (buffer-name))
               (parts (save-match-data
                        (string-match name-regexp name)
                        (list (match-string 1 name)
                              (match-string 2 name))))
               (host (or (car parts)
                         (file-remote-p default-directory 'host)))
               (directory (file-local-name default-directory))
               (description
                (if host
                    (string-join
                     (delq nil (list (cadr parts) host directory)) " ")
                  directory)))
          (push (list (number-to-string index) buffer description) entries)
          (setq index (1+ index)))))
    (setq entries (nreverse entries))
    (let* ((completions-format 'one-column)
           (completion-extra-properties
            (list :annotation-function
                  (lambda (candidate)
                    (concat " - " (nth 2 (assoc candidate entries))))))
           (choice
            (completing-read
             "Switch to Ghostel buffer (number): "
             (lambda (string predicate action)
               (if (eq action 'metadata)
                   '(metadata
                     (display-sort-function . identity)
                     (cycle-sort-function . identity))
                 (complete-with-action action entries string predicate)))
             nil t))
           (entry (assoc choice entries)))
      (unless entry
        (user-error "No Ghostel buffer selected"))
      (unless (buffer-live-p (nth 1 entry))
        (user-error "Selected Ghostel buffer no longer exists"))
      (switch-to-buffer (nth 1 entry)))))

(defvar-keymap my-ghostel-prefix-map
  :doc "Global prefix keymap for Ghostel commands.")

(define-keymap :keymap my-ghostel-prefix-map
  "t" #'my-new-ghostel
  "r" #'my-new-remote-ghostel
  "l" #'my-new-local-ghostel
  "d" #'my-ghostel-sync-remote-directory)
(keymap-global-set "C-c t" my-ghostel-prefix-map)
(global-set-key (kbd "C-c e") #'my-switch-ghostel-buffer)

(use-package ghostel
  :ensure t
  ;; 立即載入：my-new-ghostel 用 let 綁定 ghostel-buffer-name，需要它已是動態變數
  :demand t
  :bind (("C-x m" . ghostel)
         :map ghostel-semi-char-mode-map
         ("C-s"  . consult-line)
         ("C-k"  . my/ghostel-send-C-k-and-kill)
         ;; ;; I'm used to go up/down the shell history with M-n/p from eshell
         ;; ;; Simulate this behavior in ghostel by sending C-p and C-n
         ("M-p" . (lambda () (interactive) (ghostel-send-key "p" "ctrl")))
         ("M-n" . (lambda () (interactive) (ghostel-send-key "n" "ctrl")))
         :map project-prefix-map
         ("m" . ghostel-project)
         ("M" . ghostel-project-list-buffers))
  :config
  (defun my/ghostel-send-C-k-and-kill ()
    "Send `C-k' to ghostel.
Like normal Emacs `C-k'.  Kill to end of line and put content in kill-ring."
    (interactive)
    (kill-ring-save (point) (line-end-position))
    (ghostel-send-key "k" "ctrl"))

  (add-to-list 'project-switch-commands '(ghostel-project "Ghostel") t)
  (add-to-list 'project-switch-commands '(ghostel-project-list-buffers "Ghostel buffers") t)
  (add-to-list 'ghostel-eval-cmds '("magit-status-setup-buffer" magit-status-setup-buffer)))

(use-package ghostel-eshell
  :hook (eshell-load . ghostel-eshell-visual-command-mode))

(use-package ghostel-compile
  :hook (after-init . ghostel-compile-global-mode))

(use-package ghostel-shell-command
  :hook (after-init . ghostel-shell-command-global-mode))

(use-package ghostel-comint
  :hook (after-init . ghostel-comint-global-mode))

(use-package ghostel-org
  :after org)

(with-eval-after-load 'ghostel
  (define-key ghostel-mode-map (kbd "M-o") #'ace-window)
  (define-key ghostel-semi-char-mode-map (kbd "M-o") #'ace-window)
  (define-key ghostel-semi-char-mode-map (kbd "<f7>") #'my-switch-ghostel-buffer))

(provide 'my-shell)
;;; my-shell.el ends here
