extends GutTest
# MarkdownView's failure surface. The view used to fail soft: without the
# GDExtension it showed the escaped source with no notice, so the About page
# read as literal `###` and backticks. The source stays visible, but the user
# now sees why.

func test_a_missing_renderer_shows_a_notice_instead_of_raw_source():
	var view := MarkdownView.new()
	add_child_autofree(view)
	view._renderer = null
	view.render_now("# H1\n\n```bash\necho hi\n```")
	await get_tree().process_frame
	assert_push_error("Markdown renderer unavailable")
	assert_true(view._render_failed, "the failed render is recorded")
	var parsed := view.get_parsed_text()
	assert_string_contains(parsed, "Markdown renderer unavailable")
	assert_string_contains(parsed, "# H1", "the escaped source stays visible under the notice")
