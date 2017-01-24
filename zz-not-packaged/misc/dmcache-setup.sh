#!/bin/bash
# Generates a dm-cache from a caching device and a backing device using zram for metadata

CACHE_META=$1
CACHE=$2
ORIGIN=$3
CACHE_NAME=$4
CREATE_CACHE_META=false

if [ -z "$1" ]; then
	echo "Usage: dmcache-setup.sh cache_meta_device cache_device block_device name_of_cache"
	exit 1
elif [ ! -b $CACHE ] && [ ! -L $CACHE ] && [ ! -b $ORIGIN ] && [ ! -L $ORIGIN ] && [ ! -b $CACHE_META ] && [ ! -L $CACHE_META ]; then
	echo "The cache meta, cache and origin devices do not exist"
	exit 1
elif [ ! -b $CACHE_META ] && [ ! -L $CACHE_META ]; then
	echo "The cache meta device does not exist, will create"
	echo
	CREATE_CACHE_META=true
elif [ ! -b $CACHE ] && [ ! -L $CACHE ]; then
	echo "The cache device does not exist"
	exit 1
elif [ ! -b $ORIGIN ] && [ ! -L $ORIGIN ]; then
	echo "The origin device does not exist"
	exit 1
elif [ -z $CACHE_NAME ]; then
	echo "You must specify the name of the cache"
	exit 1 
fi

CACHE_SIZE=`blockdev --getsz "$CACHE"`
ORIGIN_SIZE=`blockdev --getsz "$ORIGIN"`
BS=$((32 * 1024 / 512))
FEATURE_ARGS="1 writethrough"
POLICY="mq"
POLICY_ARGS="6 sequential_threshold 5120 random_threshold 2 migration_threshold 819200"
METASIZE=$((4 * 1024 * 1024 + $CACHE_SIZE * 16 / $BS))
METASIZE_MB=$(((4 * 1024 * 1024 + $CACHE_SIZE * 16 / $BS) / 1024 / 1024 + 4))
TABLE="0 $ORIGIN_SIZE cache $CACHE_META $CACHE $ORIGIN $BS $FEATURE_ARGS $POLICY $POLICY_ARGS"

if $CREATE_CACHE_META; then
	VG=`dirname $CACHE_META`
	LV=`basename $CACHE_META`
	lvcreate -n $LV -L ${METASIZE_MB}M $VG
fi

#dmsetup remove $CACHE_NAME
echo $TABLE
dmsetup create $CACHE_NAME --table "$TABLE"
