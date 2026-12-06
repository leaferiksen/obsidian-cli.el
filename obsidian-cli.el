;;; obsidian-cli.el --- Obsidian CLI interface -*- lexical-binding: t; fill-column: 100; -*-

;; Copyright (C) 2026  Leaf Eriksen

;; Author: Leaf Eriksen <leaferiksen@gmail.com>
;; Keywords: convenience, tools
;; Package-Requires: ((emacs "30.1"))
;; URL: https://github.com/leaferiksen/obsidian-cli.el

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Obsidian CLI is an Emacs Lisp package which allows you to access the
;; superpowers of Obsidian via the app's included CLI.

;;; Code:

(defgroup obsidian-cli nil "Obsidian CLI interface." :group 'external :prefix "obsidian-cli-")

(defcustom obsidian-cli-note-extensions '("md") "List of file extensions to show in the note selection menu." :type '(repeat string) :group 'obsidian-cli)

(defcustom obsidian-cli-rename-on-save nil "Non-nil means run `obsidian-cli-rename-file' after saving files." :type 'boolean :group 'obsidian-cli)

(defcustom obsidian-cli-backup-directory "~/Notes Backup/" "Directory where `obsidian-cli-backup-vault' writes dated archives." :type 'directory :group 'obsidian-cli)

(defun obsidian-cli--call (&rest args)
  "Call obsidian with ARGS and return the output string.
Signal an error if the command fails or reports one.  The CLI
exits with code 0 even on failure, printing `Error: ...' to its
output instead, so the output must be checked as well."
  (with-temp-buffer
    (let* ((exit-code (apply #'call-process "obsidian" nil t nil args))
           (output (string-trim (buffer-string))))
      (cond
       ((not (zerop exit-code))
        (user-error "Obsidian: %s" (if (string= output "") "Command failed" output)))
       ((string-match "\\`Error:" output)
        (user-error "Obsidian: %s" (string-trim (substring output (match-end 0)))))
       (t output)))))

(defun obsidian-cli--vault () "Return the vault path from the CLI." (file-name-as-directory (obsidian-cli--call "vault" "info=path")))

;;;###autoload
(defun obsidian-cli-open-daily-note ()
  "Open today's daily note.
The parent directory and date format are derived from the preferences
set in Obsidian, but the template cannot currently be automatically
added."
  (interactive)
  (let ((vault (obsidian-cli--vault))
	(path (obsidian-cli--call "daily:path")))
    (find-file (expand-file-name path vault))))

;;;###autoload
(defun obsidian-cli-search-notes ()
  "Open a file from the Obsidian vault.
The list of included file types is `obsidian-cli-note-extensions'"
  (interactive)
  (let* ((vault (obsidian-cli--vault))
	 (files
          (let (acc)
            (dolist (ext obsidian-cli-note-extensions)
              (setq acc
		    (nconc acc (split-string (obsidian-cli--call "files" (format "ext=%s" ext)) "\n" t))))
            acc))
	 (pick (completing-read "Open note: " files nil t)))
    (find-file (expand-file-name pick vault))))

;;;###autoload
(defun obsidian-cli-search-vault (query)
  "Search the Obsidian vault for text matching QUERY and open a result.
Open the only match directly; pick from several with `completing-read'."
  (interactive "sSearch vault: ")
  (when-let* ((vault (obsidian-cli--vault))
	      (matches
               (split-string (obsidian-cli--call "search" (format "query=%s" query)) "\n" t)))
    (unless matches (user-error "No matches for %S" query))
    (find-file (expand-file-name
		(pcase matches
		 (`(,only) only)
		 (_ (completing-read "Search result: " matches nil t)))
		vault))))

;;;###autoload
(defun obsidian-cli-rename-file ()
  "Rename a .md file in the vault, if a level one heading is found.
Additionally, repair any [[wikilinks]] to the file, and navigate the
user to the new file"
  (when-let* (obsidian-cli-rename-on-save
	      (path (buffer-file-name))
	      ((string-suffix-p ".md" path))
	      (vault (obsidian-cli--vault))
	      ((string-prefix-p vault path))
	      (new
               (save-excursion
		 (goto-char (point-min))
		 (and (re-search-forward "^# \\(.+\\)$" nil t) (match-string 1))))
	      ((not (string= (file-name-base path) new))))
    ;; Let the app do the rename, since it updates links to the file too.
    ;; The CLI keeps the file in its folder, so only trust its `Renamed:
    ;; from -> to' output for where the file went -- never assume the root.
    ;; The CLI exits 0 even on failure (see `obsidian-cli--call'), so verify
    ;; the rename really happened before re-pointing the buffer, otherwise
    ;; the next save writes a duplicate under the new name.
    (let ((dest
           (condition-case-unless-debug err
               (let ((out (obsidian-cli--call "rename"
                                              (format "file=%s" (file-name-nondirectory path))
                                              (format "name=%s" new))))
                 (when (file-exists-p path)
                   (user-error "Obsidian left %S in place (duplicate note name?)"
                               (file-name-nondirectory path)))
                 (if (string-match " -> \\(.+\\)\\'" out)
                     (expand-file-name (match-string 1 out) vault)
                   (expand-file-name (concat new ".md") (file-name-directory path))))
             ;; A file Emacs just wrote may not be indexed by the app yet,
             ;; and the CLI reports "not found" for it.  Nothing can link to
             ;; a note that fresh, so a plain disk rename loses nothing.
             (user-error
              (if (and (string-match-p "not found" (error-message-string err))
                       (file-exists-p path))
                  (let ((disk-dest (expand-file-name (concat new ".md")
                                                     (file-name-directory path))))
                    (rename-file path disk-dest t)
                    (message "obsidian-cli: renamed %s (not indexed by Obsidian yet)"
                             (file-name-nondirectory path))
                    disk-dest)
                (signal (car err) (cdr err)))))))
      (unless (file-exists-p dest)
        (user-error "Obsidian renamed %s, but %S is missing"
                    (file-name-nondirectory path) dest))
      (set-visited-file-name dest t t)
      (set-buffer-modified-p nil))))

;;;###autoload
(defun obsidian-cli-zip-vault ()
  "Zip the Obsidian vault into a dated archive in `obsidian-cli-backup-directory'."
  (interactive)
  (when-let* ((dest (file-name-as-directory (expand-file-name obsidian-cli-backup-directory)))
	      (vault (obsidian-cli--vault))
	      ((file-directory-p vault)))
    (unless (executable-find "zip") (user-error "The %S command was not found on PATH" "zip"))
    (make-directory dest t)
    (let* ((vault (directory-file-name vault))
           (parent (file-name-as-directory (file-name-directory vault)))
           (archive (expand-file-name (format-time-string "%Y-%m-%d.zip") dest)))
      (when (file-exists-p archive) (delete-file archive))
      (let ((default-directory parent))
        (let ((exit (call-process "zip" nil nil t "-r" archive (file-name-nondirectory vault))))
          (unless (zerop exit) (user-error "Zip failed with exit code %d" exit))))
      (message "Created %s" archive))))

;;;###autoload
(defun obsidian-cli-jump-to-backlink ()
  "Jump to a backlink of the current file."
  (interactive)
  (when-let* ((vault (obsidian-cli--vault))
	      (path (buffer-file-name))
	      ((string-prefix-p vault path))
	      (raw (obsidian-cli--call "backlinks" (format "file=%s" (file-name-nondirectory path))))
	      (links (split-string raw "\n" t))
	      (pick
               (pcase links
		 (`(,only)
		  only)
		 (_ (completing-read "Backlink: " links nil t)))))
    (find-file (expand-file-name pick vault))))

;;;###autoload
(defvar-keymap obsidian-cli-map
  :doc "Prefix keymap for Obsidian CLI commands."
  "s" #'obsidian-cli-search-notes
  "S" #'obsidian-cli-search-vault
  "d" #'obsidian-cli-open-daily-note
  "z" #'obsidian-cli-zip-vault
  "b" #'obsidian-cli-jump-to-backlink)

;;;###autoload
(defcustom obsidian-cli-global-prefix "C-c o"
  "Global key sequence prefix for `obsidian-cli-map'.
Set to nil to disable global keybindings."
  :type '(choice (string :tag "Key prefix")
                 (const :tag "Disabled" nil))
  :group 'obsidian-cli
  :set (lambda (sym val)
         (when (and (boundp sym) (symbol-value sym))
           (keymap-global-unset (symbol-value sym) t))
         (set-default sym val)
         (when val
           (keymap-global-set val obsidian-cli-map))))

;;;###autoload
(when obsidian-cli-global-prefix
  (keymap-global-set obsidian-cli-global-prefix obsidian-cli-map))

;;;###autoload
(define-minor-mode obsidian-cli-mode
  "Toggle Obsidian CLI integration."
  :init-value nil
  :lighter " OCLI"
  :group 'obsidian-cli

  (if obsidian-cli-mode
      (add-hook 'after-save-hook #'obsidian-cli-rename-file nil t)
    (remove-hook 'after-save-hook #'obsidian-cli-rename-file t)))

(provide 'obsidian-cli)
;;; obsidian-cli.el ends here
