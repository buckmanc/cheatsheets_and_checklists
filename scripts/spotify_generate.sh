#!/usr/bin/env bash

# app link example
# spotify:playlist:5H33qeoCtEfYlWfct5La2N

# TODO find a way to not update images unless they've changed

# Check for required tools
if ! command -v jq &> /dev/null; then
    echo "jq is required but not installed. Please install jq."
    exit 1
fi
if ! command -v curl &> /dev/null; then
    echo "curl is required but not installed."
    exit 1
fi
if ! command -v magick &> /dev/null; then
    echo "ImageMagick is required but not installed."
    exit 1
fi
if ! command -v pyphash &> /dev/null; then
    echo "pyphash is required but not installed."
    exit 1
fi

gitRoot="$(git rev-parse --show-toplevel)"

imageDestDir="$gitRoot/docs/images/spotify"
files="$(find "$gitRoot/docs/" -type f -iname "*_template.md" | grep -Pi '(spotify|playlist)')"

if [[ -z "$files" ]]
then
	echo "no files found"
	exit 1
fi

mkdir -p "$imageDestDir"

xspotPath="$HOME/bin/xspot"

# use xspot to refresh the spotify token first
if [[ -x "$xspotPath" ]]
then
	"$xspotPath" --what
else
	echo "xspot is missing, so the token will also likely be missing or broken"
fi

# Load Spotify access token
token_file="$HOME/.cache/xspot_tokens.json"
if [[ ! -f "$token_file" ]]; then
    echo "Spotify token file not found at $token_file"
    echo "Please create it with your access token."
    exit 1
fi

access_token="$(jq -r '.access_token' "$token_file")"

# Function to call Spotify API
call_spotify_api() {
    local endpoint="$1"
    curl --silent --show-error --fail -H "Authorization: Bearer $access_token" "https://api.spotify.com/v1/$endpoint"
}

# Create temp directory
tempDir="$(mktemp -d)"
trap 'rm -rf "$tempDir"' EXIT

while read -r src
do
	filename="$(basename "$src")"
	echo
	echo "$filename"

	perl -i -pe 's/\?(([a-z]+=\S+)&?)+$//g' "$src"

	fileText="$(cat "$src")"
	outPath="$(echo "$src" | perl -pe 's/_template//g')"
	urls="$(echo "$fileText" | grep -iPo 'https?://(www\.)?(open\.)?spotify\.com/playlist[^\s\r\n\?]+')"

	if [[ -z "$urls" ]]
	then
		echo "no urls found"
		continue
	fi

	while read -r url
	do
		# echo "found url $url" | cut -c -"$COLUMNS"

		id="$(echo "$url" | grep -iPo "(?<=/)[a-zA-Z0-9]+(?=(\?|\s|$))")"
		appLink="spotify:playlist:$id"

		# Call Spotify API
		response="$(call_spotify_api "playlists/$id")"
		if [[ $? -ne 0 ]]; then
			echo "Failed to fetch playlist data for $id"
			exit 1
		fi

		# Parse JSON with jq
		thumbnailUrl="$(echo "$response" | jq -r '.images[0].url // empty')"
		name="$(echo "$response" | jq -r '.name // "Unknown Playlist"')"
		# owner="$(echo "$response" | jq -r '.owner.display_name // "Unknown Owner"')"
		total_tracks="$(echo "$response" | jq -r '.items.total // 0')"
		likes="$(echo "$response" | jq -r '.followers.total // 0')"

		echo -n "$name"

		if [[ -z "$thumbnailUrl" ]]; then
			echo "No thumbnail found for playlist $id"
			exit 1
		fi

		thumbnailPathLocal="$imageDestDir/$id.png"
		thumbnailPathMd="${thumbnailPathLocal//$gitRoot\/docs/..}"

		# echo "thumbnailUrl: $thumbnailUrl" | cut -c -"$COLUMNS"

		# Download to temp directory
		# allow for caching dupe playlists thumbnails from other pages
		tempThumbnail="$tempDir/$id.png"
		if [[ ! -f "$tempThumbnail" ]]
		then
			curl --silent "$thumbnailUrl" --output "$tempThumbnail"
		fi

		if [[ ! -f "$tempThumbnail" ]]
		then
			echo "failed to download thumbnail"
			exit 1
		fi

		# Resize in temp directory
		magick "$tempThumbnail" -resize '150x150' "$tempThumbnail"

		# Calculate perceptual hash of new image
		newHash="$(pyphash "$tempThumbnail")"
		if [[ -z "$newHash" ]]; then
			echo "Failed to calculate perceptual hash for new thumbnail"
			exit 1
		fi

		# Check if existing image exists and calculate its hash
		existingHash=""
		if [[ -f "$thumbnailPathLocal" ]]; then
			existingHash="$(pyphash "$thumbnailPathLocal")"
			if [[ -z "$existingHash" ]]; then
				echo "Failed to calculate perceptual hash for existing thumbnail"
				exit 1
			fi
		fi

		# Only move if hashes are different or file doesn't exist
		if [[ "$newHash" != "$existingHash" ]]; then
			echo " - new thumbnail!"
			cp "$tempThumbnail" "$thumbnailPathLocal"
		else
			echo " - thumbnail unchanged"
		fi

		# Construct desc1 and desc2 similar to original format
		desc1="$name"
		# Use middle dot (·) as separator
		desc2="$total_tracks songs · $likes likes"

		mdOut="[![playlist thumbnail]($thumbnailPathMd)]($appLink)|[$desc1]($url)|$desc2"
		fileText="${fileText//$url/$mdOut}"

	done < <( echo "$urls" )

	echo "$fileText" > "$outPath"

done < <( echo "$files" )
