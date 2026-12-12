# LR Projects

The portfolio moved from [lr101/portfolio](https://github.com/lr101/portfolio). Hugo 0.145.0 builds Markdown in `content/` with the templates in `layouts/`. The diagram, stylesheet and Space Grotesk font are in `static/`. No theme, JavaScript or external runtime is required.

From the repository root, run `hugo server --source website` for local editing or `hugo --source website --minify --panicOnWarning` to build into `website/public/`. Set `featured: true` and a numeric `weight` in a project or note to place it on the homepage. Preserve existing file names for incoming links.

## GitHub Pages

In homelab Settings → Pages, select GitHub Actions. The [workflow](../.github/workflows/homepage.yml) publishes only the generated site on main when the website or workflow changes. Run it manually to rebuild after a domain change.

Verify the project URL first. Then release lr-projects.de from the portfolio repository and assign it to homelab in Pages settings. Run Homepage again so Hugo uses the custom domain. Check HTTPS and the old project and article URLs before retiring the old deployment.

## Opening gallery

Add a web-ready artwork and a metadata-free copy of your photograph to `assets/scenes/`. Both images will be publicly visible. Append an entry to `data/scenes.yaml` using the existing title, art, photo and alt fields. Paths are relative to `assets/`. The first entry opens by default. With multiple entries Hugo adds numbered controls, navigable with the arrow keys. The photograph switch and gallery use native form controls and CSS.
