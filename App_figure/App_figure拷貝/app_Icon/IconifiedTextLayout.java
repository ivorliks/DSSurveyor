package com.common;

import java.io.File;
import com.xMapCht.R;
import android.content.Context;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

public class IconifiedTextLayout extends LinearLayout {
	/**
	 * text we use for the parent directory
	 */
	private final static String PARENT_DIR = "..";

	public IconifiedTextLayout(final Context context, final String path,
			final int position) {
		super(context);

		setOrientation(HORIZONTAL);

		final ImageView imageView = new ImageView(context);
		final File file = new File(path);

		if (position == 0 && PARENT_DIR.equals(path)) {
			imageView.setImageResource(getParentFolderImage());
		} else {
			if (file.isDirectory()) {
				imageView.setImageResource(getFolderImage());
			} else if (file.getName().endsWith("csv")) {
				imageView.setImageResource(getCSVImage());
			}
		}
		imageView.setPadding(0, 1, 5, 0);

		// create view for the directory name
		TextView textView = new TextView(context);
		textView.setHeight(50);
		textView.setText(file.getName());
		addView(imageView, new LinearLayout.LayoutParams(
				LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT));
		addView(textView, new LinearLayout.LayoutParams(
				LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT));
	}

	private int getParentFolderImage() {
		return R.drawable.upfolder;
	}

	private int getFolderImage() {
		return R.drawable.folder;
	}

	private int getCSVImage() {
		return R.drawable.csv;
	}
}